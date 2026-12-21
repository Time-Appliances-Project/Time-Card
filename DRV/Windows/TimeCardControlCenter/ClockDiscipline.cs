// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;

namespace TimeCardControlCenter
{
    internal enum DisciplineTarget { Monitor, Virtual, Windows }

    internal sealed class ClockObservation
    {
        internal long CardNs, SystemNs, WidthNs, Tick;
        internal bool Ptm, Locked;
        internal uint Source;
        internal string Path;
    }

    internal static class ClockSampler
    {
        private static long UnixNs(ulong fileTime)
        {
            return checked(((long)fileTime - 116444736000000000L) * 100);
        }

        internal static ClockObservation Bracket(TimeCardCrossTimestampRaw raw)
        {
            long start = UnixNs(raw.SystemTimeBefore100ns);
            long width = checked(UnixNs(raw.SystemTimeAfter100ns) - start);
            if (width < 0 || width > 1000000 || raw.CardTime.Nanoseconds >= 1000000000)
                throw new InvalidDataException("Invalid PHC timestamp or system bracket.");
            return new ClockObservation {
                CardNs = checked((long)raw.CardTime.Seconds * 1000000000 + raw.CardTime.Nanoseconds),
                SystemNs = start + width / 2, WidthNs = width, Tick = Stopwatch.GetTimestamp()
            };
        }

        internal static ClockObservation Project(TimeCardPtmRaw ptm, TgpioCrossTimestamp art, ulong hz)
        {
            long start = UnixNs(ptm.RequestStart100ns);
            long end = UnixNs(ptm.RequestEnd100ns);
            long anchor = UnixNs(art.SystemFileTime);
            if (hz == 0 || art.ArtCycles == 0 || ptm.RootNs == 0 || ptm.CardNs == 0 ||
                art.TscAfter < art.TscBefore || end < start || checked(end - start) > 1000000 ||
                Math.Abs(checked(anchor - end)) > 100000000)
                throw new InvalidDataException("Stale PTM or ART sample.");
            // Preserve nanosecond precision. PCIe root time must be in the local ART domain.
            long delta = checked((long)decimal.Round(ptm.RootNs - art.ArtCycles * 1000000000m / hz));
            long system = checked(anchor + delta);
            if (system < start - 1000 || system > end + 1000)
                throw new InvalidDataException("PTM root time did not correlate with local ART.");
            return new ClockObservation { CardNs = checked((long)ptm.CardNs), SystemNs = system,
                WidthNs = end - start, Ptm = true, Path = "WiWi PCIe PTM + TGPIO ART" };
        }

        internal static ClockObservation Read(TimeCardClient card, bool required)
        {
            var info = card.ReadClockInfo();
            string reason = null;
            ClockObservation result = null;
            try
            {
                var ptm = card.ReadPtm();
                long tick = Stopwatch.GetTimestamp();
                using (var gpio = new TgpioClient())
                    result = Project(ptm, gpio.Read().CrossTimestamp, gpio.Information.ArtFrequencyHz);
                result.Tick = tick;
                var check = Bracket(card.ReadClockPair());
                if (Math.Abs(checked((result.CardNs - result.SystemNs) -
                    (check.CardNs - check.SystemNs))) > check.WidthNs / 2 + 50000)
                    throw new InvalidDataException("PTM and PHC disagree.");
            }
            catch (Exception e) when (e is Win32Exception || e is IOException ||
                e is InvalidDataException || e is OverflowException || e is NotSupportedException)
            {
                if (required) throw new InvalidOperationException("PTM required. " + e.Message, e);
                reason = e.Message;
                result = null;
            }
            if (result == null)
            {
                for (int i = 0; i < 7; ++i)
                {
                    ClockObservation candidate;
                    try { candidate = Bracket(card.ReadClockPair()); }
                    catch (InvalidDataException) { continue; }
                    if (result == null || candidate.WidthNs < result.WidthNs) result = candidate;
                }
                if (result == null) throw new InvalidDataException("No usable PHC brackets.");
                result.Path = "PHC midpoint · PTM unavailable (" + reason + ")";
            }
            result.Locked = info.ClockStatus != uint.MaxValue && (info.ClockStatus & 1) != 0;
            result.Source = info.ClockSelect;
            return result;
        }
    }

    internal sealed class ClockServo
    {
        private readonly DisciplineTarget target;
        private readonly long bias;
        private ClockObservation previous;
        private double integral;
        private long virtualOffset;
        internal long ErrorNs { get; private set; }
        internal long TargetNs { get; private set; }
        internal double Ppm { get; private set; }

        internal ClockServo(DisciplineTarget target, int cardMinusUtcSeconds)
        {
            if (Math.Abs((long)cardMinusUtcSeconds) > 100) throw new ArgumentOutOfRangeException();
            this.target = target;
            bias = cardMinusUtcSeconds * 1000000000L;
        }

        private static double Bound(double value) { return Math.Max(-100, Math.Min(100, value)); }

        internal void Update(ClockObservation s, long now)
        {
            checked
            {
                if (now < s.Tick || now - s.Tick > Stopwatch.Frequency / 4)
                    throw new InvalidOperationException("Stale observation. Restart the loop.");
                long difference = s.CardNs - bias - s.SystemNs;
                if (target == DisciplineTarget.Windows && (!s.Locked ||
                    Math.Abs(difference) > 100000000 || s.WidthNs > 50000))
                    throw new InvalidOperationException("Windows slew requires PHC lock, a bracket within 50 µs and an offset within 100 ms.");
                double dt = 0;
                if (previous != null)
                {
                    dt = (s.Tick - previous.Tick) / (double)Stopwatch.Frequency;
                    if (dt <= 0 || dt > 2.5 || s.CardNs <= previous.CardNs ||
                        s.SystemNs <= previous.SystemNs || s.Source != previous.Source ||
                        (target != DisciplineTarget.Monitor && (s.Ptm != previous.Ptm ||
                        Math.Abs((s.SystemNs - previous.SystemNs) - dt * 1e9) > 5000000 ||
                        Math.Abs((s.CardNs - previous.CardNs) - dt * 1e9) > 5000000)))
                        throw new InvalidOperationException("Clock discontinuity, sample gap or source change. Restart the loop.");
                }
                if (target == DisciplineTarget.Virtual)
                    virtualOffset = previous == null ? difference :
                        virtualOffset + (long)Math.Round(Ppm * 1000 * dt);
                TargetNs = s.SystemNs + virtualOffset;
                ErrorNs = difference - virtualOffset;
                if (target != DisciplineTarget.Monitor)
                {
                    // Positive phase error means the target is behind. Gains operate on µs.
                    double proportional = 0.55 * ErrorNs / 1000.0;
                    double next = Bound(integral + 0.09 * ErrorNs / 1000.0 * dt);
                    if (Math.Abs(proportional + next) <= 100 ||
                        Math.Sign(proportional + next) != Math.Sign(ErrorNs)) integral = next;
                    Ppm = Bound(proportional + integral);
                }
                previous = s;
            }
        }
    }
}
