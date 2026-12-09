// Copyright (c) 2026 Ahmad Byagowi.
using System;

namespace TimeCardControlCenter
{
    // The adjustable clock is an ART-backed software clock, not a change to
    // the hardware counter. Decimal preserves differences above 2^53.
    public sealed class TgpioClock
    {
        private readonly ulong frequency;
        private ulong anchorArt;
        private decimal anchorNanoseconds, trim;
        private bool anchored;
        public TgpioClockMode Mode { get; private set; }
        public decimal TrimPartsPerBillion { get { return trim; } }
        public decimal PairingUncertaintyNanoseconds { get; private set; }
        public TgpioClock(ulong frequency)
        {
            if (frequency == 0) throw new ArgumentOutOfRangeException("frequency");
            this.frequency = frequency;
        }
        public void Select(TgpioClockMode mode, TgpioCrossTimestamp cross, uint numerator, uint denominator)
        {
            if ((uint)mode > 2 || cross == null || cross.TscAfter < cross.TscBefore || numerator == 0 || denominator == 0)
                throw new ArgumentException("Invalid TGPIO clock pairing.");
            Mode = mode; anchorArt = cross.ArtCycles;
            anchorNanoseconds = mode == TgpioClockMode.RawArt ? Raw(anchorArt) : (decimal)cross.SystemFileTime * 100;
            trim = 0; anchored = true;
            PairingUncertaintyNanoseconds = (decimal)(cross.TscAfter - cross.TscBefore) * denominator / numerator * 1000000000m / frequency / 2 + 100;
        }
        public decimal Raw(ulong art) { return (decimal)art * 1000000000m / frequency; }
        public decimal At(ulong art)
        {
            if (!anchored) throw new InvalidOperationException("Select a clock mode first.");
            return anchorNanoseconds + ((decimal)art - anchorArt) * 1000000000m / frequency * (1 + trim / 1000000000m);
        }
        public ulong ToArt(decimal clockNanoseconds)
        {
            if (!anchored) throw new InvalidOperationException("Select a clock mode first.");
            decimal cycles = anchorArt + (clockNanoseconds - anchorNanoseconds) / 1000000000m * frequency / (1 + trim / 1000000000m);
            if (cycles < 0 || cycles > ulong.MaxValue) throw new ArgumentOutOfRangeException("clockNanoseconds");
            return (ulong)decimal.Round(cycles, 0, MidpointRounding.AwayFromZero);
        }
        public void Adjust(ulong nowArt, decimal offsetNanoseconds, decimal partsPerBillion)
        {
            if (Mode != TgpioClockMode.Adjustable) throw new InvalidOperationException("Only the adjustable TGPIO clock accepts offset and frequency changes.");
            if (Math.Abs(partsPerBillion) > 500000m) throw new ArgumentOutOfRangeException("partsPerBillion");
            anchorNanoseconds = At(nowArt) + offsetNanoseconds; anchorArt = nowArt; trim = partsPerBillion;
        }
        public ulong DurationCycles(decimal nanoseconds)
        {
            if (nanoseconds <= 0) throw new ArgumentOutOfRangeException("nanoseconds");
            decimal cycles = nanoseconds * frequency / 1000000000m / (1 + trim / 1000000000m);
            if (cycles < 1 || cycles > ulong.MaxValue / 4) throw new ArgumentOutOfRangeException("nanoseconds", "The interval is outside the hardware range.");
            return (ulong)decimal.Round(cycles, 0, MidpointRounding.AwayFromZero);
        }
    }

}
