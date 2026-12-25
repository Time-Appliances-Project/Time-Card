// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.Collections.Generic;

namespace TimeCardControlCenter
{
    public enum TgpioClockMode { RawArt, Adjustable, WindowsUtc }
    public enum TgpioDirection { Off = 0, Input = 1, Output = 2 }
    public enum TgpioEdge { Rising = 0, Falling = 1, Both = 2 }
    public sealed class TgpioAvailability
    {
        public bool Supported { get; set; }
        public bool Ready { get; set; }
        public string Board { get; set; }
        public string Reason { get; set; }
    }
    public static class TgpioBoardProfile
    {
        internal const string ProArt = "ProArt Z890-CREATOR WIFI";
        internal const string Models = "selected ASUS and ASRock models listed in the Windows TGPIO guide";
        internal static bool IsAsRock(string board)
        {
            board = (board ?? "").Trim();
            return string.Equals(board, "SP2C741D16-2T", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "W790D8UD-1L1N2T/BCM", StringComparison.OrdinalIgnoreCase);
        }

        internal static string DisplayName(string board)
        {
            return (IsAsRock(board) ? "ASRock " : "ASUS ") + board.Trim();
        }

        private static bool IsSingle(string board)
        {
            return string.Equals(board, "Pro WS W790E-SAGE SE", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "ROG MAXIMUS Z790 EXTREME", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "ROG STRIX Z690-I GAMING WIFI", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "ROG STRIX Z790-G GAMING WIFI", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "ROG MAXIMUS Z690 EXTREME", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "Pro WS W790-ACE", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, "ROG STRIX Z790-I GAMING WIFI", StringComparison.OrdinalIgnoreCase);
        }

        internal static bool Matches(string board, uint count, ulong first, ulong second)
        {
            board = (board ?? "").Trim();
            ulong expected = FirstAddress(board);
            if (expected == 0 || first != expected) return false;
            return IsSingle(board) ? count == 1 : count == 2 && second == expected + 0x100;
        }

        public static ulong FirstAddress(string board)
        {
            board = (board ?? "").Trim();
            if (string.Equals(board, "Pro WS W890E-SAGE SE", StringComparison.OrdinalIgnoreCase)) return 0xF6801210UL;
            if (IsSingle(board) || IsAsRock(board) ||
                string.Equals(board, "ROG MAXIMUS Z890 EXTREME", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(board, ProArt, StringComparison.OrdinalIgnoreCase)) return 0xFE001210UL;
            return 0;
        }
    }
    [Flags]
    public enum TgpioFeatures : uint
    {
        Capture = 1, PeriodicOutput = 2, CrossTimestamp = 4,
        InvertOutput = 8, AsymmetricDuty = 16, OneShot = 32,
        PhaseAdjustment = 64, OutputWatchdog = 128
    }

    public sealed class TgpioInformation
    {
        public ulong ArtFrequencyHz { get; set; }
        public uint TscNumerator { get; set; }
        public uint TscDenominator { get; set; }
        public ulong TscAdjust { get; set; }
        public uint BlockCount { get; set; }
        public ulong[] Addresses { get; set; }
        public TgpioFeatures Features { get; set; }
        public bool HypervisorPresent { get; set; }
        public string DriverVersion { get; set; }
        public decimal ResolutionNanoseconds { get { return ArtFrequencyHz == 0 ? 0 : 1000000000m / ArtFrequencyHz; } }
    }

    public sealed class TgpioBlockStatus
    {
        public uint Block { get; set; }
        public TgpioDirection Direction { get; set; }
        public uint Control { get; set; }
        public ulong Compare { get; set; }
        public ulong Interval { get; set; }
        public ulong EventCount { get; set; }
        public bool TrackedHigh { get; set; }
    }

    public sealed class TgpioCapture
    {
        public uint Block { get; set; }
        public ulong EventCount { get; set; }
        public ulong ArtCycles { get; set; }
        public ulong TscNow { get; set; }
        public ulong SystemFileTime { get; set; }
    }

    public sealed class TgpioCrossTimestamp
    {
        public ulong TscBefore { get; set; }
        public ulong TscAfter { get; set; }
        public ulong SystemFileTime { get; set; }
        public ulong ArtCycles { get; set; }
    }

    public sealed class TgpioSnapshot
    {
        public DateTime ObservedUtc { get; set; }
        public TgpioBlockStatus[] Blocks { get; set; }
        public TgpioCapture[] Captures { get; set; }
        public TgpioCrossTimestamp CrossTimestamp { get; set; }
    }

    public sealed class TgpioPinSettings
    {
        public TgpioDirection Direction { get; set; }
        public TgpioEdge Edge { get; set; }
        public decimal PeriodNanoseconds { get; set; }
        public decimal DutyPercent { get; set; }
        public decimal PhaseNanoseconds { get; set; }
        public decimal StartDelayNanoseconds { get; set; }
        public decimal PulseNanoseconds { get; set; }
        public bool AlignUtc { get; set; }
        public TgpioPinSettings()
        {
            PeriodNanoseconds = 1000000000m; DutyPercent = 50;
            StartDelayNanoseconds = 1000000000m; PulseNanoseconds = 100000000m;
        }
    }

    public sealed class TgpioSettings
    {
        public decimal PairPeriodNanoseconds { get; set; }
        public decimal PairPhaseDegrees { get; set; }
        public int SchemaVersion { get; set; }
        public TgpioPinSettings[] Pins { get; set; }
        public int PollMilliseconds { get; set; }
        public int HistoryLimit { get; set; }
        public bool TdcEnabled { get; set; }
        public uint StartBlock { get; set; }
        public decimal CableCorrectionNanoseconds { get; set; }
        public decimal ExpectedInputPeriodNanoseconds { get; set; }
        public TgpioClockMode ClockMode { get; set; }
        public decimal ClockOffsetNanoseconds { get; set; }
        public decimal RateTrimPartsPerBillion { get; set; }
        public bool StopOnDisconnect { get; set; }
        public TgpioSettings()
        {
            PairPeriodNanoseconds = 1000000m;
            SchemaVersion = 1; Pins = new[] { new TgpioPinSettings(), new TgpioPinSettings() };
            PollMilliseconds = 10; HistoryLimit = 2000;
            ExpectedInputPeriodNanoseconds = 1000000000m;
            StopOnDisconnect = true;
        }
    }

    public sealed class TgpioTimestampRecord
    {
        public long Sequence { get; set; }
        public DateTime ObservedUtc { get; set; }
        public uint Block { get; set; }
        public string Counter { get; set; }
        public string ArtTicks { get; set; }
        public ulong CounterDelta { get; set; }
        public ulong OverwrittenEvents { get; set; }
        public decimal? IntervalNanoseconds { get; set; }
        public decimal? ObservedSpanNanoseconds { get; set; }
        public decimal PhaseNanoseconds { get; set; }
    }

    public sealed class TgpioTdcRecord
    {
        public long Sequence { get; set; }
        public DateTime ObservedUtc { get; set; }
        public uint StartBlock { get; set; }
        public string StartArtTicks { get; set; }
        public string StopArtTicks { get; set; }
        public decimal SignedTicks { get; set; }
        public decimal RawNanoseconds { get; set; }
        public decimal CorrectedNanoseconds { get; set; }
        public ulong OverwrittenEvents { get; set; }
    }

    public sealed class TgpioAnalysisBatch
    {
        public List<TgpioTimestampRecord> Timestamps { get; private set; }
        public List<TgpioTdcRecord> Measurements { get; private set; }
        public List<uint> ResetBlocks { get; private set; }
        public TgpioAnalysisBatch()
        {
            Timestamps = new List<TgpioTimestampRecord>();
            Measurements = new List<TgpioTdcRecord>(); ResetBlocks = new List<uint>();
        }
    }
}
