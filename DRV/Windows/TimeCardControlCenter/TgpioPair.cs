using System;
using System.IO;

namespace TimeCardControlCenter
{
    // Both comparators use the same ART sample. Broker calls can take different
    // amounts of time without changing the requested separation.
    internal sealed class TgpioPair
    {
        private readonly ulong frequency;
        internal readonly ulong HalfTicks, OffsetTicks;
        internal readonly decimal PeriodNs, OffsetNs, Degrees;

        internal static void Validate(decimal periodNs, decimal degrees)
        {
            if (periodNs < 2 || periodNs > 86400000000000m)
                throw new InvalidDataException("Enter a paired period from 2 ns to 24 hours.");
            if (degrees < 0 || degrees >= 360)
                throw new InvalidDataException("Enter a phase from 0 up to, but excluding, 360 degrees.");
        }

        internal TgpioPair(ulong frequency, decimal periodNs, decimal degrees)
        {
            Validate(periodNs, degrees);
            this.frequency = frequency;
            var art = new TgpioClock(frequency);
            HalfTicks = art.DurationCycles(periodNs / 2);
            ulong ticks = 2 * HalfTicks;
            OffsetTicks = (ulong)decimal.Round(ticks * degrees / 360m, 0, MidpointRounding.AwayFromZero);
            if (degrees != 0 && (OffsetTicks == 0 || OffsetTicks == ticks))
                throw new InvalidDataException("This phase rounds to a full cycle or zero. Increase the period or change the angle.");
            PeriodNs = art.Raw(ticks);
            OffsetNs = art.Raw(OffsetTicks);
            Degrees = 360m * OffsetTicks / ticks;
        }

        internal void Arm(Func<TgpioSnapshot> read, Action<uint, ulong, ulong, ulong> start, Action stopOwned)
        {
            TgpioSnapshot now = read();
            if (now.Blocks.Length != 2) throw new InvalidOperationException("Paired output requires two TGPIO blocks.");
            foreach (var pin in now.Blocks)
                if (pin.Direction != TgpioDirection.Off || pin.TrackedHigh || (pin.Control & 1) != 0)
                    throw new InvalidOperationException("Both pins must be stopped with low latches before starting a pair.");
            ulong first = checked(now.CrossTimestamp.ArtCycles + frequency);
            ulong second = checked(first + OffsetTicks);
            start(0, HalfTicks, HalfTicks, first);
            try
            {
                start(1, HalfTicks, HalfTicks, second);
                var armed = read();
                if (armed.CrossTimestamp.ArtCycles >= first)
                    throw new InvalidOperationException("Missed the paired start deadline. Retry when the system is less busy.");
                foreach (var pin in armed.Blocks)
                    if (pin.Direction != TgpioDirection.Output || pin.Interval != HalfTicks)
                        throw new InvalidOperationException("The hardware did not confirm both output intervals.");
            }
            catch (Exception failure)
            {
                try { stopOwned(); }
                catch (Exception cleanup)
                {
                    throw new InvalidOperationException("Paired start failed and stop could not be confirmed. Check both pins. " +
                        failure.Message + " " + cleanup.Message, failure);
                }
                throw;
            }
        }
    }
}
