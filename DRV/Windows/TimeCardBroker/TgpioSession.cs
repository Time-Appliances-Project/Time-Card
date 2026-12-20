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
                    for (uint i = 0; i < 2; i++) if (coordinator.Owners[i] == this) Stop(i);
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
        private void Stop(uint block, bool graceful = true)
        {
            byte[] request = TgpioProtocol.Words(block);
            if (graceful) WaitForLow(block);
            hardware.Execute(TgpioProtocol.Stop, request);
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
            TgpioSnapshot snapshot = retainMask == 0 ? null : hardware.Snapshot();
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
