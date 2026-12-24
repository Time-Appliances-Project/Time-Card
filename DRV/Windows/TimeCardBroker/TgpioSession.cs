// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Threading;

namespace TimeCardControlCenter
{
    // One coordinator for all authenticated sessions in this broker process.
    internal sealed class TgpioCoordinator
    {
        internal readonly object Gate = new object();
        internal readonly TgpioSession[] Owners = new TgpioSession[2];
    }
    internal sealed class TgpioSession : IDisposable
    {
        private readonly TgpioCoordinator coordinator;
        private readonly ITgpioHardware hardware;
        private readonly BrokerAccess access;
        private readonly ulong[] firstRise = new ulong[2];
        private readonly ulong[] halfPeriod = new ulong[2];
        private bool closed;
        internal TgpioSession(TgpioCoordinator coordinator, ITgpioHardware hardware, BrokerAccess access)
        {
            this.coordinator = coordinator; this.hardware = hardware; this.access = access;
        }
        internal byte[] Information() { return TgpioProtocol.EncodeInformation(hardware.Information, access); }
        internal byte[] Execute(int operation, byte[] input)
        {
            BrokerAccess required = TgpioProtocol.Validate(operation, input);
            if ((access & required) != required) throw new UnauthorizedAccessException("TGPIO configuration permission is required.");
            TgpioProtocol.CheckFeatures(operation, input, hardware.Information);
            lock (coordinator.Gate)
            {
                if (closed) throw new ObjectDisposedException("TgpioSession");
                if (operation == TgpioProtocol.Snapshot) return TgpioProtocol.EncodeSnapshot(hardware.Snapshot());
                if (operation == TgpioProtocol.Close)
                {
                    Close(TgpioProtocol.U32(input, 0)); return new byte[0];
                }
                if (operation == TgpioProtocol.StopAll)
                {
                    StopOwned();
                    return new byte[0];
                }
                if (operation == TgpioProtocol.Inputs)
                {
                    // Validate and reserve both before changing either input.
                    CheckAvailable(0); CheckAvailable(1);
                    coordinator.Owners[0] = coordinator.Owners[1] = this;
                    try
                    {
                        firstRise[0] = firstRise[1] = 0;
                        hardware.Execute(TgpioProtocol.Input, TgpioProtocol.Words(0, 1, TgpioProtocol.U32(input, 0), 0));
                        hardware.Execute(TgpioProtocol.Input, TgpioProtocol.Words(1, 1, TgpioProtocol.U32(input, 4), 0));
                    }
                    catch { StopOwnedBestEffort(0); StopOwnedBestEffort(1); throw; }
                    return new byte[0];
                }
                uint block = TgpioProtocol.U32(input, 0);
                CheckAvailable(block);
                if (operation == TgpioProtocol.Stop || operation == TgpioProtocol.Input && TgpioProtocol.U32(input, 4) == 0)
                    Stop(block);
                else
                {
                    bool previouslyOwned = coordinator.Owners[block] == this;
                    coordinator.Owners[block] = this;
                    try
                    {
                        if (operation == TgpioProtocol.Output) WaitForLow(block);
                        hardware.Execute(operation, input);
                        if (operation == TgpioProtocol.Output)
                        {
                            ulong high = TgpioProtocol.U64(input, 8), low = TgpioProtocol.U64(input, 16);
                            firstRise[block] = low == 0 || low == high ? TgpioProtocol.U64(input, 24) : 0;
                            halfPeriod[block] = high;
                        }
                        else if (operation != TgpioProtocol.Watchdog) firstRise[block] = 0;
                    }
                    catch
                    {
                        // A failed multi-register arm may already have changed the pin.
                        // Retire it, and release a new lease only after successful stop.
                        if (operation == TgpioProtocol.Input || operation == TgpioProtocol.Output || operation == TgpioProtocol.Pulse)
                            StopOwnedBestEffort(block);
                        else if (!previouslyOwned) coordinator.Owners[block] = null;
                        throw;
                    }
                }
                return new byte[0];
            }
        }
        private void CheckAvailable(uint block)
        {
            if (block >= hardware.Information.BlockCount) throw new InvalidDataException("This TGPIO block is not present.");
            if (coordinator.Owners[block] != null && coordinator.Owners[block] != this)
                throw new Win32Exception(170, "This TGPIO pin is controlled by another app session. Disconnect that session before changing it.");
        }
        // Disabling the pin forces the pad low but preserves the toggle latch.
        // A high latch would become visible again as soon as EN is set. Never
        // issue a conditioning pulse or change the driver's polarity estimate.
        private void WaitForLow(uint block)
        {
            ulong first = firstRise[block], half = halfPeriod[block];
            ulong frequency = hardware.Information.ArtFrequencyHz;
            if (first == 0 || half == 0 || half > frequency / 2) return;
            try
            {
                // A full pin snapshot can take longer than a half cycle. Use it
                // once to check the running mode, then poll only the ART clock.
                TgpioBlockStatus pin = hardware.Snapshot().Blocks[block];
                if (pin.Direction != TgpioDirection.Output || pin.Interval != half) return;
                long budgetMs = 25 + (long)(1000m * half / frequency);
                // A stale cross-timestamp can land a stop in the next high
                // interval. Give short waves time for the I/O latency to settle.
                if (half >= frequency / 10000) budgetMs = Math.Max(250L, budgetMs);
                ulong guard = Math.Min(frequency / 400, 3 * half / 4);
                ulong previous = 0;
                var timer = Stopwatch.StartNew();
                do
                {
                    ulong now = hardware.ArtNow();
                    bool fresh = previous != 0 && now > previous && now - previous <= half / 5;
                    previous = now;
                    if (now < first && first - now > guard && !pin.TrackedHigh) return;
                    if (now >= first)
                    {
                        ulong phase = (now - first) % (2 * half);
                        if (phase >= half && phase < 2 * half - guard)
                        {
                            if (fresh) return;
                            continue;
                        }
                        ulong untilLow = phase < half ? half - phase : 3 * half - phase;
                        if (untilLow > frequency / 200)
                        {
                            Thread.Sleep(Math.Min(50, (int)(1000m * untilLow / frequency) - 2));
                            continue;
                        }
                    }
                    Thread.SpinWait(32);
                } while (timer.ElapsedMilliseconds < budgetMs);
            }
            catch (Win32Exception) { } // A failed status read must never block disarm.
            catch (IOException) { }
            catch (InvalidDataException) { }
        }
        // The signed driver has no group stop. For short paired square waves
        // choose the same numbered falling edge for both pins before either
        // write. A separate clock freshness loop after the first write can
        // otherwise leave one output running for hundreds of cycles.
        internal static ulong UntilFall(ulong elapsed, ulong half)
        {
            ulong period = 2 * half;
            ulong phase = elapsed % period;
            return phase < half ? half - phase : period - (phase - half);
        }

        private bool TryPlanStop(out ulong first, out ulong second)
        {
            first = second = 0;
            ulong half = halfPeriod[0], hz = hardware.Information.ArtFrequencyHz;
            if (coordinator.Owners[0] != this || coordinator.Owners[1] != this ||
                hardware.Information.DriverVersion != "18.0.0.4" ||
                hz < 10000 || half < hz / 2000 || half > hz / 1000 || halfPeriod[1] != half ||
                firstRise[0] == 0 || firstRise[1] < firstRise[0] || firstRise[1] - firstRise[0] >= 2 * half)
                return false;
            try
            {
                var snapshot = hardware.Snapshot();
                for (int i = 0; i < 2; i++)
                {
                    var pin = snapshot.Blocks[i];
                    if (pin.Direction != TgpioDirection.Output || pin.Interval != half || pin.Compare == 0)
                        return false;
                }

                // A single fast read can occur within a burst of slow I/O.
                // Wait for stable latency while BOTH outputs are still running.
                // Only use the last, bracketed ART sample for the deadlines.
                decimal scale = (decimal)Stopwatch.Frequency / hz;
                long low = (long)(half * scale);
                long begin = Stopwatch.GetTimestamp();
                ulong previous = snapshot.CrossTimestamp.ArtCycles;
                ulong stableSince = previous;
                do
                {
                    long before = Stopwatch.GetTimestamp();
                    ulong now = hardware.ArtNow();
                    long after = Stopwatch.GetTimestamp();
                    long span = after - before;
                    if (now < firstRise[1] || now < previous) return false;
                    bool fast = span >= 0 && span <= low / 6 && now > previous && now - previous <= half / 5;
                    previous = now;
                    // A brief fast burst is not enough to cover both writes.
                    // Require stable I/O for the full worst-case interval from
                    // choosing a cycle through the delayed pin's falling edge.
                    if (!fast) stableSince = now;
                    if (now - stableSince < 4 * half) continue;

                    ulong until = UntilFall(now - firstRise[0], half);
                    ulong lag = firstRise[1] - firstRise[0];
                    if (ulong.MaxValue - now < until + lag) return false;
                    first = now + until;
                    second = first + lag;
                    return true;
                } while (Stopwatch.GetTimestamp() - begin < Stopwatch.Frequency / 4);
            }
            catch (Win32Exception) { }
            catch (IOException) { }
            catch (InvalidDataException) { }
            return false;
        }

        // Keep reading the device clock between writes. A user-mode timer
        // alone cannot tell whether the I/O path has become slow again.
        private bool InStopWindow(ulong fall, ulong half)
        {
            long begin = Stopwatch.GetTimestamp();
            long low = (long)((decimal)half * Stopwatch.Frequency / hardware.Information.ArtFrequencyHz);
            try
            {
                do
                {
                    long before = Stopwatch.GetTimestamp();
                    ulong now = hardware.ArtNow();
                    long after = Stopwatch.GetTimestamp();
                    long span = after - before;
                    if (now < fall || span < 0 || span > low / 4) continue;
                    // Budget sample age and phase together. A 110 us read just
                    // after a fall can be safer than a 20 us read late in low.
                    // Always reserve at least half of low for the stop write.
                    ulong phase = (now - fall) % (2 * half);
                    if (phase < half / 3 && (long)phase * low < (long)half * (low / 2 - span))
                        return true;
                } while (Stopwatch.GetTimestamp() - begin < Stopwatch.Frequency / 100);
            }
            catch (Win32Exception) { }
            catch (IOException) { }
            catch (InvalidDataException) { }
            return false;
        }

        private void StopAt(uint block, byte[] request, ulong fall)
        {
            if (!InStopWindow(fall, halfPeriod[block]))
            {
                Stop(block);
                return;
            }
            hardware.Execute(TgpioProtocol.Stop, request);
            firstRise[block] = 0;
            coordinator.Owners[block] = null;
        }

        private void StopOwned()
        {
            ulong first, second;
            if (TryPlanStop(out first, out second))
            {
                byte[] a = TgpioProtocol.Words(0), b = TgpioProtocol.Words(1);
                try { StopAt(0, a, first); }
                finally { StopAt(1, b, second); }
                return;
            }
            try { if (coordinator.Owners[0] == this) Stop(0); }
            finally { if (coordinator.Owners[1] == this) Stop(1); }
        }

        private void Stop(uint block, bool graceful = true)
        {
            byte[] request = TgpioProtocol.Words(block);
            // Use the driver's bounded low-phase stop where available.
            // The ordinary stop remains mandatory on every fallback path.
            var native = hardware as ITgpioLowStop;
            if (!graceful || native == null || halfPeriod[block] < 5000 ||
                halfPeriod[block] > 25000 || !native.TryStopLow(block))
            {
                if (graceful) WaitForLow(block);
                hardware.Execute(TgpioProtocol.Stop, request);
            }
            firstRise[block] = 0;
            coordinator.Owners[block] = null;
        }
        private void StopOwnedBestEffort(uint block)
        {
            if (coordinator.Owners[block] != this) return;
            try { Stop(block, false); } catch (Win32Exception) { } catch (IOException) { }
        }
        private void Close(uint retainMask)
        {
            // Only an explicit graceful close may leave an owned output running.
            if (retainMask == 0) { StopOwned(); closed = true; return; }
            TgpioSnapshot snapshot = hardware.Snapshot();
            for (uint i = 0; i < 2; i++)
                if (coordinator.Owners[i] == this)
                {
                    if ((retainMask & (1u << (int)i)) != 0 && snapshot.Blocks[i].Direction == TgpioDirection.Output)
                        coordinator.Owners[i] = null;
                    else Stop(i);
                }
            closed = true;
        }
        public void Dispose()
        {
            lock (coordinator.Gate)
            {
                if (!closed)
                {
                    for (uint i = 0; i < 2; i++) StopOwnedBestEffort(i);
                    closed = true;
                }
                hardware.Dispose();
            }
        }
    }
}
