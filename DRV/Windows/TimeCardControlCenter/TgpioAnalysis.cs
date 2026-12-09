// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.Globalization;

namespace TimeCardControlCenter
{
    public sealed class TgpioStatistics
    {
        public ulong Count { get; private set; }
        public decimal Last { get; private set; }
        public decimal Minimum { get; private set; }
        public decimal Maximum { get; private set; }
        public decimal Mean { get; private set; }
        private double squareDeviation;
        public double StandardDeviation { get { return Count < 2 ? 0 : Math.Sqrt(Math.Max(0, squareDeviation / (Count - 1))); } }
        public void Add(decimal value)
        {
            if (Count == ulong.MaxValue) throw new InvalidOperationException("Statistics sample limit reached. Reset the statistics.");
            Count++; Last = value;
            if (Count == 1) { Minimum = Maximum = Mean = value; squareDeviation = 0; return; }
            Minimum = Math.Min(Minimum, value); Maximum = Math.Max(Maximum, value);
            decimal difference = value - Mean;
            Mean += difference / Count;
            squareDeviation += (double)difference * (double)(value - Mean);
        }
        public void Reset() { Count = 0; Last = Minimum = Maximum = Mean = 0; squareDeviation = 0; }
    }

    // All differences are taken in the hardware ART domain before conversion.
    // No wall-clock arrival time participates in interval or TDC measurement.
    public sealed class TgpioAnalysis
    {
        private sealed class Pin
        {
            internal bool Baseline, HasCapture, SkipBaselineInterval;
            internal ulong Count, Art;
            internal DateTime LastObservedUtc, StartedUtc;
            internal readonly TgpioStatistics Intervals = new TgpioStatistics();
            internal readonly TgpioStatistics Phases = new TgpioStatistics();
            internal ulong Lost;
        }
        private readonly Pin[] pins = { new Pin(), new Pin() };
        private readonly ulong frequency;
        private bool tdcEnabled, pending;
        private uint startBlock, pendingBlock;
        private ulong pendingArt, pendingLost;
        private decimal correction;
        private long timestampSequence, tdcSequence;
        public TgpioStatistics TdcStatistics { get; private set; }
        public ulong TdcOverwrittenEvents { get; private set; }
        public bool TdcPending { get { return pending; } }

        public TgpioAnalysis(ulong artFrequency)
        {
            if (artFrequency == 0) throw new ArgumentOutOfRangeException("artFrequency");
            frequency = artFrequency; TdcStatistics = new TgpioStatistics();
        }
        public TgpioStatistics Intervals(uint block) { return GetPin(block).Intervals; }
        public TgpioStatistics Phases(uint block) { return GetPin(block).Phases; }
        public ulong Overwritten(uint block) { return GetPin(block).Lost; }
        public DateTime StartedUtc(uint block) { return GetPin(block).StartedUtc; }
        public DateTime LastObservedUtc(uint block) { return GetPin(block).LastObservedUtc; }
        private Pin GetPin(uint block)
        {
            if (block > 1) throw new ArgumentOutOfRangeException("block");
            return pins[block];
        }
        public void SetTdc(bool enabled, uint start, decimal cableCorrectionNanoseconds)
        {
            if (start > 1) throw new ArgumentOutOfRangeException("start");
            if (enabled != tdcEnabled || start != startBlock || correction != cableCorrectionNanoseconds)
            {
                pending = false; TdcStatistics.Reset(); TdcOverwrittenEvents = 0;
            }
            tdcEnabled = enabled; startBlock = start; correction = cableCorrectionNanoseconds;
        }
        public void ResetPin(uint block)
        {
            Pin p = GetPin(block); p.Baseline = false; p.HasCapture = false; p.SkipBaselineInterval = true; p.Lost = 0;
            p.Intervals.Reset(); p.Phases.Reset(); p.LastObservedUtc = p.StartedUtc = DateTime.MinValue;
            pending = false;
        }
        public void ResetStatistics()
        {
            foreach (Pin p in pins) { p.Intervals.Reset(); p.Phases.Reset(); p.Lost = 0; }
            TdcStatistics.Reset(); TdcOverwrittenEvents = 0; pending = false;
        }
        public decimal Nanoseconds(decimal cycles) { return cycles * 1000000000m / frequency; }
        public TgpioAnalysisBatch Process(TgpioSnapshot snapshot)
        {
            if (snapshot == null || snapshot.Captures == null) throw new ArgumentNullException("snapshot");
            var batch = new TgpioAnalysisBatch();
            // Fixed block order matches the Linux poll worker. Bipolar sign is
            // derived from the timestamps, including pairs in one poll window.
            for (uint block = 0; block < 2; block++)
            {
                TgpioCapture capture = null;
                foreach (TgpioCapture c in snapshot.Captures)
                    if (c != null && c.Block == block) { capture = c; break; }
                if (capture == null) continue;
                Pin pin = pins[block];
                if (!pin.Baseline)
                {
                    pin.StartedUtc = snapshot.ObservedUtc; pin.Baseline = true; pin.Count = capture.EventCount; pin.Art = capture.ArtCycles;
                    pin.HasCapture = !pin.SkipBaselineInterval && (capture.EventCount != 0 || capture.ArtCycles != 0);
                    pin.SkipBaselineInterval = false;
                    continue;
                }
                ulong delta = unchecked(capture.EventCount - pin.Count);
                if (delta == 0) continue;
                if (delta > ulong.MaxValue / 2 || capture.ArtCycles < pin.Art)
                {
                    pin.Count = capture.EventCount; pin.Art = capture.ArtCycles; pin.HasCapture = capture.EventCount != 0 || capture.ArtCycles != 0;
                    pending = false; batch.ResetBlocks.Add(block); continue;
                }
                ulong lost = delta - 1;
                pin.Lost = AddSaturated(pin.Lost, lost);
                decimal? span = pin.HasCapture ? (decimal?)Nanoseconds((decimal)capture.ArtCycles - pin.Art) : null;
                decimal? interval = delta == 1 ? span : null;
                if (interval.HasValue) pin.Intervals.Add(interval.Value);
                decimal phase = Nanoseconds(capture.ArtCycles % frequency);
                if (phase >= 500000000m) phase -= 1000000000m;
                pin.Phases.Add(phase); pin.LastObservedUtc = snapshot.ObservedUtc;
                var record = new TgpioTimestampRecord {
                    Sequence = ++timestampSequence, ObservedUtc = snapshot.ObservedUtc, Block = block,
                    Counter = capture.EventCount.ToString(CultureInfo.InvariantCulture),
                    ArtTicks = capture.ArtCycles.ToString(CultureInfo.InvariantCulture),
                    CounterDelta = delta, OverwrittenEvents = lost,
                    IntervalNanoseconds = interval, ObservedSpanNanoseconds = span, PhaseNanoseconds = phase
                };
                batch.Timestamps.Add(record);
                if (tdcEnabled) Pair(capture, lost, snapshot.ObservedUtc, batch);
                pin.Count = capture.EventCount; pin.Art = capture.ArtCycles; pin.HasCapture = true;
            }
            return batch;
        }
        private void Pair(TgpioCapture capture, ulong lost, DateTime observedUtc, TgpioAnalysisBatch batch)
        {
            TdcOverwrittenEvents = AddSaturated(TdcOverwrittenEvents, lost);
            if (!pending || pendingBlock == capture.Block)
            {
                pending = true; pendingBlock = capture.Block; pendingArt = capture.ArtCycles;
                pendingLost = lost; return;
            }
            ulong start = capture.Block == startBlock ? capture.ArtCycles : pendingArt;
            ulong stop = capture.Block == startBlock ? pendingArt : capture.ArtCycles;
            decimal ticks = (decimal)stop - start;
            decimal raw = Nanoseconds(ticks);
            var result = new TgpioTdcRecord {
                Sequence = ++tdcSequence, ObservedUtc = observedUtc, StartBlock = startBlock,
                StartArtTicks = start.ToString(CultureInfo.InvariantCulture), StopArtTicks = stop.ToString(CultureInfo.InvariantCulture),
                SignedTicks = ticks, RawNanoseconds = raw, CorrectedNanoseconds = raw - correction,
                OverwrittenEvents = AddSaturated(pendingLost, lost)
            };
            TdcStatistics.Add(result.CorrectedNanoseconds); batch.Measurements.Add(result); pending = false;
        }
        private static ulong AddSaturated(ulong a, ulong b) { return ulong.MaxValue - a < b ? ulong.MaxValue : a + b; }
    }
}
