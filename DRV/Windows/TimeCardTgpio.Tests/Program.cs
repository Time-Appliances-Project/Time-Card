// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using TimeCardControlCenter;

internal static class Program
{
    private static int assertions;
    private static readonly DateTime Observed = new DateTime(2026, 12, 9, 0, 0, 0, DateTimeKind.Utc);
    private static void Check(bool value, string message)
    {
        assertions++; if (!value) throw new Exception(message);
    }
    private static TgpioCapture C(uint block, ulong count, ulong art)
    {
        return new TgpioCapture { Block = block, EventCount = count, ArtCycles = art };
    }
    private static TgpioSnapshot S(params TgpioCapture[] captures)
    {
        return new TgpioSnapshot { ObservedUtc = Observed, Captures = captures };
    }
    public static void Main()
    {
        Intervals(); Bipolar(); RepeatedStarts(); CounterBehavior(); ExactArithmetic(); Statistics();
        Protocol(); HypervisorOutputs(); OutputStop(); Ownership(); ClockMapping(); Settings(); Setup();
        Console.WriteLine("PASS: " + assertions + " TGPIO acquisition and statistics assertions");
    }
    private static void Setup()
    {
        const string w890 = "Pro WS W890E-SAGE SE";
        const string z890 = "ROG MAXIMUS Z890 EXTREME";
        const string proArt = "ProArt Z890-CREATOR WIFI";
        foreach (string board in new[] { proArt, "  proart z890-creator wifi ", z890, w890 })
        {
            string profile = new TimeCardHardwareSetup.HardwarePlan(board, "", "").Profile;
            Check(profile == (board == w890 ? "W890" : "Z890"), "installer exact profile");
            Check(TgpioBoardProfile.FirstAddress(board) == (board == w890 ? 0xF6801210UL : 0xFE001210UL),
                "broker and installer agree on the first block");
        }
        foreach (string board in new[] {
            "SP2C741D16-2T",
            "W790D8UD-1L1N2T/BCM",
            "Pro WS W790E-SAGE SE",
            "ROG MAXIMUS Z790 EXTREME",
            "ROG STRIX Z690-I GAMING WIFI",
            "ROG STRIX Z790-G GAMING WIFI",
            "ROG MAXIMUS Z690 EXTREME",
            "Pro WS W790-ACE",
            "ROG STRIX Z790-I GAMING WIFI" })
        {
            bool dual = board == "SP2C741D16-2T" || board == "W790D8UD-1L1N2T/BCM";
            string product = " " + board.ToLowerInvariant() + " ";
            var plan = new TimeCardHardwareSetup.HardwarePlan(product, "", "");
            Check(plan.Profile == (dual ? "FE00Dual" : "FE00Single"), "installer profile for " + board);
            Check(TgpioBoardProfile.Matches(product, dual ? 2u : 1u, 0xFE001210, dual ? 0xFE001310UL : 0UL), "driver map " + board);
            Check(!TgpioBoardProfile.Matches(product, dual ? 1u : 2u, 0xFE001210, 0xFE001310), "wrong count " + board);
            Check(!TgpioBoardProfile.Matches(product, dual ? 2u : 1u, 0xF6801210, 0xF6801310), "wrong address " + board);
            if (dual) Check(!TgpioBoardProfile.Matches(product, 2, 0xFE001210, 0xF6801310), "wrong second address");
            var probe = new TgpioAvailability { Board = product, Supported = true };
            var setup = TgpioSetup.Check(() => probe, () => "");
            Check(setup.CanSetUp && setup.Profile == plan.DisplayName &&
                setup.Profile == (dual ? "ASRock " : "ASUS ") + product.Trim(), "setup name " + board);
            probe.Ready = true;
            Check(TgpioSetup.Check(() => probe, () => "").Ready, "ready " + board);
            probe.Supported = false;
            Check(!TgpioSetup.Check(() => probe, () => "").CanSetUp, "legacy broker " + board);
        }
        foreach (string board in new[] { null, "", "Z890", "ProArt Z890", proArt + " II", "ProArt Z790-CREATOR WIFI",
            "W790D8UD-1L1N", "SP2C741D16X-2T", "Z690-I", "ROG STRIX Z790-I GAMING WIFI II" })
        {
            Check(new TimeCardHardwareSetup.HardwarePlan(board, "", "").Profile == null &&
                TgpioBoardProfile.FirstAddress(board) == 0, "reject other boards in installer and broker");
        }
        Func<string> noFallback = () => { throw new Exception("Unexpected firmware lookup"); };
        var available = new TgpioAvailability { Board = z890, Supported = true, Ready = true };
        var state = TgpioSetup.Check(() => available, noFallback);
        Check(state.Ready && !state.CanSetUp, "configured systems skip setup");
        available.Ready = false;
        available.Reason = "Profile mismatch";
        state = TgpioSetup.Check(() => available, noFallback);
        Check(!state.Ready && state.CanSetUp && state.Profile == "ASUS " + z890 &&
              state.Reason == available.Reason, "known board with unavailable driver");
        available.Supported = false;
        Check(!TgpioSetup.Check(() => available, noFallback).CanSetUp, "broker rejection is final");
        available.Board = proArt;
        state = TgpioSetup.Check(() => available, noFallback);
        Check(!state.Ready && !state.CanSetUp && state.Reason.Contains("Update the broker"), "legacy ProArt broker rejection");
        available.Supported = true;
        state = TgpioSetup.Check(() => available, noFallback);
        Check(!state.Ready && state.CanSetUp && state.Profile == "ASUS " + proArt, "ProArt driver setup");
        available.Ready = true;
        state = TgpioSetup.Check(() => available, noFallback);
        Check(state.Ready && !state.CanSetUp, "ProArt ready");
        foreach (int code in new[] { 2, 1060, 1062, 87 })
        {
            Func<TgpioAvailability> missing = () => { throw new Win32Exception(code); };
            state = TgpioSetup.Check(missing, () => proArt);
            Check(!state.Ready && state.CanSetUp && state.Profile == "ASUS " + proArt, "ProArt firmware detection");
            state = TgpioSetup.Check(missing, () => w890);
            Check(!state.Ready && state.CanSetUp && state.Profile == "ASUS " + w890, "setup for missing or old broker");
            foreach (string board in new[] { "", "Z890", w890 + " II", "Other" })
            {
                state = TgpioSetup.Check(missing, () => board);
                Check(!state.CanSetUp && !state.Ready, "never guess a board profile");
            }
        }
        state = TgpioSetup.Check(() => { throw new Win32Exception(5, "Install or repair"); }, noFallback);
        Check(!state.Ready && !state.CanSetUp && state.Reason.Contains("denied access") &&
              !state.Reason.Contains("repair"), "denied access does not imply a broken installation");
        foreach (Exception error in new Exception[] { new UnauthorizedAccessException(),
                new InvalidDataException(), new Win32Exception(231) })
        {
            state = TgpioSetup.Check(() => { throw error; }, noFallback);
            Check(!state.Ready && !state.CanSetUp && state.Reason == error.Message, "no setup for access or transport errors");
        }
    }
    private static void Throws<T>(Action action, string name) where T : Exception
    {
        try { action(); } catch (T) { Check(true, name); return; }
        throw new Exception("Expected " + typeof(T).Name + ": " + name);
    }
    private static TgpioSnapshot CompleteSnapshot()
    {
        return new TgpioSnapshot { ObservedUtc = Observed, CrossTimestamp = new TgpioCrossTimestamp { ArtCycles = ulong.MaxValue - 1 },
            Blocks = new[] { new TgpioBlockStatus { Block = 0, Direction = TgpioDirection.Input }, new TgpioBlockStatus { Block = 1 } },
            Captures = new[] { C(0, ulong.MaxValue, 9007199254740993UL), null } };
    }
    private static TgpioInformation Info()
    {
        return new TgpioInformation { ArtFrequencyHz = 25000000, TscNumerator = 100, TscDenominator = 1, BlockCount = 2,
            Addresses = new[] { 0xF6801210UL, 0xF6801310UL }, Features = TgpioFeatures.Capture | TgpioFeatures.PeriodicOutput, DriverVersion = "18.0.0.4" };
    }
    private static void Protocol()
    {
        BrokerAccess access;
        TgpioInformation result = TgpioProtocol.DecodeInformation(TgpioProtocol.EncodeInformation(Info(), BrokerAccess.Read), out access);
        Check(access == BrokerAccess.Read && result.ArtFrequencyHz == 25000000 && result.DriverVersion == "18.0.0.4", "TGPIO information round trip");
        byte[] data = TgpioProtocol.EncodeSnapshot(CompleteSnapshot());
        TgpioSnapshot s = TgpioProtocol.DecodeSnapshot(data);
        Check(data.Length == 192 && s.Captures[0].ArtCycles == 9007199254740993UL && s.Captures[0].EventCount == ulong.MaxValue && s.Captures[1] == null, "binary capture preserves every uint64 bit");
        Check(TgpioBoardProfile.FirstAddress("Pro WS W890E-SAGE SE") == 0xF6801210UL && TgpioBoardProfile.FirstAddress("ROG MAXIMUS Z890 EXTREME") == 0xFE001210UL, "verified motherboard profiles");
        Check(TgpioBoardProfile.FirstAddress("Unverified board") == 0 && TgpioBoardProfile.FirstAddress(null) == 0, "unverified boards are unavailable");
        var availability = TgpioProtocol.DecodeAvailability(TgpioProtocol.EncodeAvailability(new TgpioAvailability { Supported = true, Ready = true, Board = "Pro WS W890E-SAGE SE", Reason = "Ready" }));
        Check(availability.Ready && availability.Supported && availability.Board == "Pro WS W890E-SAGE SE", "availability round trip");
        Check(TgpioProtocol.Validate(TgpioProtocol.Availability, null) == BrokerAccess.Read, "compatibility query is read-only");
        byte[] badFlags = TgpioProtocol.EncodeAvailability(new TgpioAvailability()); badFlags[4] = 2;
        Throws<InvalidDataException>(() => TgpioProtocol.DecodeAvailability(badFlags), "ready cannot be reported on an unsupported platform");
        for (int op = TgpioProtocol.Open; op <= TgpioProtocol.Availability; op++)
        {
            int copy = op;
            Throws<InvalidDataException>(() => TgpioProtocol.Validate(copy, new byte[33]), "reject malformed operation " + op);
        }
        Throws<InvalidDataException>(() => TgpioProtocol.Validate(2000, new byte[0]), "unknown TGPIO operation");
        Throws<InvalidDataException>(() => TgpioProtocol.Validate(TgpioProtocol.Input, TgpioProtocol.Words(2, 1, 0, 0)), "block range");
        Throws<InvalidDataException>(() => TgpioProtocol.Validate(TgpioProtocol.Input, TgpioProtocol.Words(0, 1, 0, 1)), "reserved input field");
        Throws<InvalidDataException>(() => TgpioProtocol.Validate(TgpioProtocol.Inputs, TgpioProtocol.Words(0, 3)), "edge range");
        Throws<InvalidDataException>(() => TgpioProtocol.Validate(TgpioProtocol.Close, TgpioProtocol.Words(4)), "retained mask range");
        Check(TgpioProtocol.Validate(TgpioProtocol.Close, TgpioProtocol.Words(0)) == BrokerAccess.Read, "read-only session may close without writes");
        data[4] = 4;
        Throws<InvalidDataException>(() => TgpioProtocol.DecodeSnapshot(data), "capture mask range");
    }
    private sealed class FakeHardware : ITgpioHardware
    {
        internal readonly List<int> Calls = new List<int>();
        internal bool FailSecondInput;
        internal readonly TgpioSnapshot State = CompleteSnapshot();
        private readonly TgpioInformation information = Info();
        public TgpioInformation Information { get { return information; } }
        internal Func<ulong> Clock;
        public ulong ArtNow() { return Clock == null ? State.CrossTimestamp.ArtCycles : Clock(); }
        internal Action OnSnapshot;
        public TgpioSnapshot Snapshot() { if (OnSnapshot != null) OnSnapshot(); return State; }
        public void Execute(int op, byte[] data)
        {
            Calls.Add(op); uint block = TgpioProtocol.U32(data, 0);
            if (op == TgpioProtocol.Input && block == 1 && FailSecondInput) throw new Win32Exception(31);
            State.Blocks[block].Direction = op == TgpioProtocol.Input ? TgpioDirection.Input : op == TgpioProtocol.Output ? TgpioDirection.Output : TgpioDirection.Off;
        }
        public void Dispose() { }
    }
    private static void HypervisorOutputs()
    {
        var coordinator = new TgpioCoordinator();
        var hw = new FakeHardware();
        hw.Information.HypervisorPresent = true;
        BrokerAccess access;
        var output = TgpioProtocol.Words(0, 0, 12500000, 0, 12500000, 0, 0, 0);
        var pulse = TgpioProtocol.Words(0, 0, 1250000, 0, 0, 0, 0, 0);
        var phase = TgpioProtocol.Words(0, 0, 1, 0);
        using (var reader = new TgpioSession(coordinator, hw, BrokerAccess.Read))
        using (var writer = new TgpioSession(coordinator, hw, BrokerAccess.Read | BrokerAccess.Configure))
        {
            var info = TgpioProtocol.DecodeInformation(writer.Information(), out access);
            Check(info.HypervisorPresent && (access & BrokerAccess.Configure) != 0, "hypervisor advisory survives broker exchange");
            Throws<UnauthorizedAccessException>(() => reader.Execute(TgpioProtocol.Output, output), "output still requires configuration permission");
            Throws<Win32Exception>(() => writer.Execute(TgpioProtocol.Pulse, pulse), "one-shot needs driver support");
            Throws<Win32Exception>(() => writer.Execute(TgpioProtocol.Phase, phase), "phase adjustment needs driver support");
            Throws<Win32Exception>(() => writer.Execute(TgpioProtocol.Output, TgpioProtocol.Words(0, 0, 2, 0, 3, 0, 0, 0)), "asymmetric duty needs driver support");
            hw.Information.Features &= ~TgpioFeatures.PeriodicOutput;
            Throws<Win32Exception>(() => writer.Execute(TgpioProtocol.Output, output), "periodic output needs driver support");
            Check(hw.Calls.Count == 0 && coordinator.Owners[0] == null, "rejections never touch hardware");
            hw.Information.Features |= TgpioFeatures.PeriodicOutput;
            writer.Execute(TgpioProtocol.Output, output);
            Check(hw.State.Blocks[0].Direction == TgpioDirection.Output && coordinator.Owners[0] == writer, "authorized periodic output with hypervisor");
            hw.Information.Features |= TgpioFeatures.OneShot | TgpioFeatures.PhaseAdjustment;
            writer.Execute(TgpioProtocol.Phase, phase);
            writer.Execute(TgpioProtocol.Pulse, pulse);
            Check(hw.Calls.Count == 3 && hw.Calls[1] == TgpioProtocol.Phase && hw.Calls[2] == TgpioProtocol.Pulse, "advertised timing operations allowed");
        }
        Check(hw.Calls.Count == 4 && hw.Calls[3] == TgpioProtocol.Stop && coordinator.Owners[0] == null, "disconnect stops output under hypervisor");
    }
    private static void OutputStop()
    {
        var hw = new FakeHardware();
        var pin = hw.State.Blocks[0];
        var session = new TgpioSession(new TgpioCoordinator(), hw, BrokerAccess.Read | BrokerAccess.Configure);
        byte[] output = TgpioProtocol.Words(0, 0, 12500, 0, 12500, 0, 100000, 0);
        session.Execute(TgpioProtocol.Output, output);
        pin.Interval = 12500;
        var times = new Queue<ulong>(new ulong[] { 124990, 125001, 137501, 137502 });
        hw.Clock = () => times.Dequeue();
        session.Execute(TgpioProtocol.StopAll, null);
        Check(times.Count == 0 && hw.Calls.Count == 2 && hw.Calls[1] == TgpioProtocol.Stop,
            "near rise, high and stale low deferred until safe low without extra pulses");
        session.Execute(TgpioProtocol.Output, output);
        times.Enqueue(101000); times.Enqueue(113000); times.Enqueue(113001);
        session.Execute(TgpioProtocol.Output, output);
        Check(times.Count == 0 && hw.Calls.Count == 4, "active rearm waits for low");
        times.Enqueue(1000);
        session.Execute(TgpioProtocol.Stop, TgpioProtocol.Words(0));
        Check(times.Count == 0 && pin.Direction == TgpioDirection.Off, "cancel before scheduled start");
        pin.Interval = 25000000;
        session.Execute(TgpioProtocol.Output, TgpioProtocol.Words(0, 0, 25000000, 0, 25000000, 0, 100000, 0));
        session.Execute(TgpioProtocol.Stop, TgpioProtocol.Words(0));
        Check(pin.Direction == TgpioDirection.Off, "long-period stop bounded");
        hw.Clock = null;
        pin.Interval = 12500;
        hw.OnSnapshot = () => { throw new Win32Exception(31); };
        session.Execute(TgpioProtocol.Output, output);
        session.Execute(TgpioProtocol.StopAll, null);
        Check(pin.Direction == TgpioDirection.Off, "readback error cannot block stop");
        hw.OnSnapshot = null;
        session.Execute(TgpioProtocol.Output, output);
        hw.OnSnapshot = () => { throw new InvalidDataException("short driver reply"); };
        session.Execute(TgpioProtocol.StopAll, null);
        Check(pin.Direction == TgpioDirection.Off, "malformed status cannot block stop");
        hw.OnSnapshot = null;
        session.Execute(TgpioProtocol.Output, output);
        hw.OnSnapshot = () => { throw new Exception("unexpected cleanup read"); };
        session.Dispose();
        Check(pin.Direction == TgpioDirection.Off, "unexpected disconnect disarms immediately");
    }
    private static void Ownership()
    {
        var single = new FakeHardware();
        single.Information.BlockCount = 1;
        using (var one = new TgpioSession(new TgpioCoordinator(), single, BrokerAccess.Read | BrokerAccess.Configure))
        {
            Throws<InvalidDataException>(() => one.Execute(TgpioProtocol.Inputs, TgpioProtocol.Words(0, 0)), "single block rejects TDC");
            Throws<InvalidDataException>(() => one.Execute(TgpioProtocol.Input, TgpioProtocol.Words(1, 1, 0, 0)), "no second block");
            Check(single.Calls.Count == 0, "reject before changing pin zero");
            one.Execute(TgpioProtocol.Input, TgpioProtocol.Words(0, 1, 0, 0));
            one.Execute(TgpioProtocol.StopAll, null);
            Check(single.Calls.Count == 2, "only first block armed and stopped");
        }
        var coordinator = new TgpioCoordinator(); var hardware = new FakeHardware();
        var first = new TgpioSession(coordinator, hardware, BrokerAccess.Read | BrokerAccess.Configure);
        var second = new TgpioSession(coordinator, hardware, BrokerAccess.Read | BrokerAccess.Configure);
        var reader = new TgpioSession(coordinator, hardware, BrokerAccess.Read);
        first.Execute(TgpioProtocol.Input, TgpioProtocol.Words(0, 1, 0, 0));
        Throws<Win32Exception>(() => second.Execute(TgpioProtocol.Inputs, TgpioProtocol.Words(0, 0)), "TDC cannot steal another session's pin");
        Check(hardware.Calls.Count == 1 && coordinator.Owners[1] == null, "TDC reserves atomically before touching hardware");
        Throws<UnauthorizedAccessException>(() => reader.Execute(TgpioProtocol.Stop, TgpioProtocol.Words(0)), "read cannot stop another session");
        reader.Dispose(); Check(hardware.Calls.Count == 1 && coordinator.Owners[0] == first, "reader disconnect does not change pins");
        Throws<Win32Exception>(() => first.Execute(TgpioProtocol.Pulse, new byte[] { 0,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0 }), "unsupported pulse rejected before touching owned pin");
        Check(hardware.Calls.Count == 1 && coordinator.Owners[0] == first, "capability rejection preserves existing configuration");
        second.Execute(TgpioProtocol.StopAll, null); Check(hardware.Calls.Count == 1, "stop all is limited to owned pins");
        first.Dispose(); Check(hardware.State.Blocks[0].Direction == TgpioDirection.Off && coordinator.Owners[0] == null, "unexpected disconnect retires owned pin");
        second.Execute(TgpioProtocol.Inputs, TgpioProtocol.Words(0, 0));
        second.Execute(TgpioProtocol.Close, TgpioProtocol.Words(3));
        Check(coordinator.Owners[0] == null && coordinator.Owners[1] == null && hardware.State.Blocks[0].Direction == TgpioDirection.Off, "retention never leaves input ownership behind");
        second.Dispose();
        first = new TgpioSession(coordinator, hardware, BrokerAccess.Read | BrokerAccess.Configure);
        byte[] output = new byte[32]; output[8] = 1;
        first.Execute(TgpioProtocol.Output, output); first.Execute(TgpioProtocol.Close, TgpioProtocol.Words(1)); first.Dispose();
        Check(hardware.State.Blocks[0].Direction == TgpioDirection.Output && coordinator.Owners[0] == null, "explicit close may retain output");
        first = new TgpioSession(coordinator, hardware, BrokerAccess.Read | BrokerAccess.Configure); hardware.FailSecondInput = true;
        Throws<Win32Exception>(() => first.Execute(TgpioProtocol.Inputs, TgpioProtocol.Words(0, 0)), "partial arm failure reported");
        Check(coordinator.Owners[0] == null && coordinator.Owners[1] == null && hardware.State.Blocks[0].Direction == TgpioDirection.Off, "partial TDC arm rolls back both pins");
        first.Dispose();
    }
    private static void ClockMapping()
    {
        var clock = new TgpioClock(25000000);
        var pair = new TgpioCrossTimestamp { ArtCycles = 9007199254740993UL, TscBefore = 1000, TscAfter = 1100, SystemFileTime = 134000000000000000UL };
        clock.Select(TgpioClockMode.RawArt, pair, 100, 1);
        Check(clock.At(pair.ArtCycles + 1) - clock.At(pair.ArtCycles) == 40, "ART mapping retains one tick above 2^53");
        Check(clock.ToArt(clock.At(pair.ArtCycles + 25000000)) == pair.ArtCycles + 25000000, "clock to ART round trip");
        Throws<InvalidOperationException>(() => clock.Adjust(pair.ArtCycles, 0, 1), "raw ART cannot be adjusted");
        clock.Select(TgpioClockMode.Adjustable, pair, 100, 1);
        decimal before = clock.At(pair.ArtCycles);
        clock.Adjust(pair.ArtCycles, 17, 1000);
        Check(clock.At(pair.ArtCycles) == before + 17 && clock.At(pair.ArtCycles + 25000000) - clock.At(pair.ArtCycles) == 1000001000m, "adjustable clock offset and ppb scale");
        Check(clock.DurationCycles(1000000000m) == 24999975, "output period follows adjusted rate");
        Check(clock.PairingUncertaintyNanoseconds == 120, "pairing reports TSC window and system time quantization");
        Throws<ArgumentOutOfRangeException>(() => clock.Adjust(pair.ArtCycles, 0, 500001), "rate bound");
        clock.Select(TgpioClockMode.WindowsUtc, pair, 100, 1);
        Check(clock.At(pair.ArtCycles) == (decimal)pair.SystemFileTime * 100, "Windows FILETIME pairing");
        Throws<InvalidOperationException>(() => clock.Adjust(pair.ArtCycles, 0, 1), "UTC pairing does not change Windows clock");
    }
    private static void Settings()
    {
        var settings = new TgpioSettings(); TgpioSettingsStore.Validate(settings);
        settings.PollMilliseconds = 0; Throws<InvalidDataException>(() => TgpioSettingsStore.Validate(settings), "zero poll period");
        settings.PollMilliseconds = 10; settings.Pins[0].DutyPercent = 100;
        Throws<InvalidDataException>(() => TgpioSettingsStore.Validate(settings), "invalid duty");
        settings.Pins[0].DutyPercent = 50; settings.Pins[1].Direction = TgpioDirection.Output;
        string path = Path.Combine(Path.GetTempPath(), "tgpio-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            TgpioSettingsStore.Save(path, settings); TgpioSettings roundTrip = TgpioSettingsStore.Load(path);
            Check(roundTrip.Pins[1].Direction == TgpioDirection.Output && roundTrip.StopOnDisconnect, "settings retain intent without automatic arming");
            settings.CableCorrectionNanoseconds = -17; TgpioSettingsStore.Save(path, settings);
            Check(TgpioSettingsStore.Load(path).CableCorrectionNanoseconds == -17, "atomic settings replacement");
        }
        finally { File.Delete(path); }
    }
    private static void Intervals()
    {
        var a = new TgpioAnalysis(25000000);
        Check(a.Process(S(C(0, 100, 25000000))).Timestamps.Count == 0, "baseline is not a new edge");
        var b = a.Process(S(C(0, 101, 50000000)));
        Check(b.Timestamps.Count == 1 && b.Timestamps[0].IntervalNanoseconds == 1000000000m, "W890 hardware one-second interval");
        Check(b.Timestamps[0].PhaseNanoseconds == 0, "phase uses ART seconds");
        Check(a.Process(S(C(0, 101, 50000000))).Timestamps.Count == 0, "repeated polling does not duplicate a capture");
        b = a.Process(S(C(0, 104, 125000000)));
        Check(b.Timestamps[0].CounterDelta == 3 && b.Timestamps[0].OverwrittenEvents == 2, "overwritten captures are counted");
        Check(b.Timestamps[0].IntervalNanoseconds == null && b.Timestamps[0].ObservedSpanNanoseconds == 3000000000m, "a gap is not invented individual intervals");
        Check(a.Intervals(0).Count == 1 && a.Overwritten(0) == 2, "gap does not contaminate interval jitter statistics");
        Check(a.LastObservedUtc(0) == Observed, "arrival time is observability metadata");
        b = a.Process(S(C(0, 105, 143750000)));
        Check(b.Timestamps[0].PhaseNanoseconds == -250000000m, "phase wraps at half an ART second");
        a.ResetStatistics();
        Check(a.Intervals(0).Count == 0 && a.Overwritten(0) == 0, "reset statistics");
        Check(a.Process(S(C(0, 105, 143750000))).Timestamps.Count == 0, "reset statistics retains capture baseline");
        a = new TgpioAnalysis(25000000); a.Process(S(C(0, 0, 0)));
        b = a.Process(S(C(0, 1, 2500000000000UL)));
        Check(b.Timestamps[0].IntervalNanoseconds == null && a.Intervals(0).Count == 0, "first edge after an empty latch is not an interval since ART zero");
        b = a.Process(S(C(0, 2, 2500025000000UL)));
        Check(b.Timestamps[0].IntervalNanoseconds == 1000000000m, "second edge starts valid fresh-input interval statistics");
        a.ResetPin(0); a.Process(S(C(0, 20, 25000000))); b = a.Process(S(C(0, 21, 2500000000000UL)));
        Check(b.Timestamps[0].IntervalNanoseconds == null, "rearming discards an old latch from the previous input epoch");
    }
    private static TgpioAnalysis Armed(uint start)
    {
        var a = new TgpioAnalysis(38400000);
        a.SetTdc(true, start, 0); a.Process(S(C(0, 0, 0), C(1, 0, 0))); return a;
    }
    private static void Bipolar()
    {
        var a = Armed(0);
        var b = a.Process(S(C(0, 1, 1000), C(1, 1, 1384)));
        Check(b.Measurements.Count == 1 && b.Measurements[0].RawNanoseconds == 10000m, "same-poll positive TDC");
        a = Armed(0); b = a.Process(S(C(0, 1, 1384), C(1, 1, 1000)));
        Check(b.Measurements[0].RawNanoseconds == -10000m, "same-poll Stop before Start remains negative");
        a = Armed(1); b = a.Process(S(C(0, 1, 1000), C(1, 1, 1384)));
        Check(b.Measurements[0].RawNanoseconds == -10000m && b.Measurements[0].StartBlock == 1, "swapped physical roles");
        a = Armed(0); Check(a.Process(S(C(1, 1, 1000))).Measurements.Count == 0 && a.TdcPending, "Stop can arm a bipolar measurement");
        b = a.Process(S(C(0, 1, 1384)));
        Check(b.Measurements[0].SignedTicks == -384, "cross-poll negative pairing");
        a.SetTdc(true, 1, 7);
        Check(!a.TdcPending && a.TdcStatistics.Count == 0, "role or correction changes begin a new statistical epoch");
        b = a.Process(S(C(0, 2, 2000), C(1, 2, 2384)));
        Check(b.Measurements[0].RawNanoseconds == -10000m && b.Measurements[0].CorrectedNanoseconds == -10007m, "raw and calibrated values stay distinct");
        a.SetTdc(false, 1, 7); b = a.Process(S(C(0, 3, 3000), C(1, 3, 3384)));
        Check(b.Measurements.Count == 0 && b.Timestamps.Count == 2, "disabling TDC retains timestamp logging");
    }
    private static void RepeatedStarts()
    {
        var a = Armed(0);
        a.Process(S(C(0, 1, 1000))); a.Process(S(C(0, 2, 2000)));
        var b = a.Process(S(C(1, 1, 2384)));
        Check(b.Measurements[0].RawNanoseconds == 10000m, "repeated Start uses latest hardware timestamp");
        a.Process(S(C(0, 5, 3000))); b = a.Process(S(C(1, 2, 3384)));
        Check(a.TdcOverwrittenEvents == 2 && b.Measurements[0].OverwrittenEvents == 2, "TDC gaps remain visible in the result");
        Check(!a.TdcPending && a.TdcStatistics.Count == 2, "completed pair retires pending state");
    }
    private static void CounterBehavior()
    {
        var a = new TgpioAnalysis(1);
        a.Process(S(C(0, ulong.MaxValue, 10)));
        var b = a.Process(S(C(0, 0, 11)));
        Check(b.Timestamps.Count == 1 && b.Timestamps[0].CounterDelta == 1, "64-bit event counter rollover");
        b = a.Process(S(C(0, 100, 110)));
        Check(b.Timestamps[0].OverwrittenEvents == 99, "large known gap");
        b = a.Process(S(C(0, 2, 111)));
        Check(b.ResetBlocks.Count == 1 && b.Timestamps.Count == 0, "counter reset is not a huge false event delta");
        b = a.Process(S(C(0, 3, 1)));
        Check(b.ResetBlocks.Count == 1 && b.Measurements.Count == 0, "ART reset invalidates the epoch");
        a.ResetPin(0); Check(a.Process(S(C(0, 5, 10))).Timestamps.Count == 0, "reconfiguration establishes a new baseline");
    }
    private static void ExactArithmetic()
    {
        var a = Armed(0); ulong large = 18014398509481984UL;
        var b = a.Process(S(C(0, 1, large), C(1, 1, large + 1)));
        Check(b.Measurements[0].SignedTicks == 1 && b.Measurements[0].RawNanoseconds > 26m, "one ART tick survives timestamps beyond double integer precision");
        a = Armed(0); b = a.Process(S(C(0, 1, ulong.MaxValue - 1), C(1, 1, ulong.MaxValue)));
        Check(b.Measurements[0].SignedTicks == 1, "unsigned 64-bit ART timestamps are not cast to signed integers");
        a = Armed(0); b = a.Process(S(C(0, 1, ulong.MaxValue), C(1, 1, 1)));
        Check(b.Measurements[0].SignedTicks == 1m - ulong.MaxValue, "full-range negative duration");
        Check(b.Measurements[0].StartArtTicks == ulong.MaxValue.ToString(System.Globalization.CultureInfo.InvariantCulture), "raw export retains every digit");
        bool rejected = false; try { new TgpioAnalysis(0); } catch (ArgumentOutOfRangeException) { rejected = true; }
        Check(rejected, "zero frequency rejected");
    }
    private static void Statistics()
    {
        var s = new TgpioStatistics(); s.Add(-1); s.Add(0); s.Add(1);
        Check(s.Count == 3 && s.Mean == 0 && s.Minimum == -1 && s.Maximum == 1 && s.StandardDeviation == 1, "bipolar sample statistics");
        s.Reset(); decimal center = 100000000000000000000m;
        s.Add(center - 1); s.Add(center); s.Add(center + 1);
        Check(s.Mean == center && s.StandardDeviation == 1, "small dispersion at large absolute durations");
        s.Reset(); s.Add(-480000000000000000000m); s.Add(480000000000000000000m);
        Check(s.Mean == 0 && !double.IsInfinity(s.StandardDeviation), "large valid durations do not overflow variance arithmetic");
    }
}
