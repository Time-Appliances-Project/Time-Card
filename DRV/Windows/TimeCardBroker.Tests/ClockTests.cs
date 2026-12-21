// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace TimeCardControlCenter
{
    internal static partial class Tests
    {
        private static void MustStop(Action action, string reason)
        {
            try { action(); }
            catch (InvalidOperationException) { count++; return; }
            throw new Exception("Servo failed to stop on " + reason);
        }

        private static void CheckClocks()
        {
            long hz = Stopwatch.Frequency;
            const ulong epoch = 116444736000000000UL;
            Check(Marshal.SizeOf(typeof(TimeCardPtmRaw)) == 64, "PTM ABI");
            var p = new TimeCardPtmRaw { CardNs = 12000000000, RootNs = 2000001000,
                RequestStart100ns = epoch + 100000000, RequestEnd100ns = epoch + 100000020 };
            var art = new TgpioCrossTimestamp { SystemFileTime = epoch + 100001000, ArtCycles = 50002500 };
            var sample = ClockSampler.Project(p, art, 25000000);
            Check(sample.SystemNs == 10000001000 && sample.WidthNs == 2000 && sample.Ptm, "ART projection");
            p.RootNs += 1000000000;
            Reject(() => ClockSampler.Project(p, art, 25000000), "unrelated root time");
            var pair = new TimeCardCrossTimestampRaw {
                CardTime = new TimeCardTimeRaw { Seconds = 1700000000, Nanoseconds = 123 },
                SystemTimeBefore100ns = epoch + 17000000000000000, SystemTimeAfter100ns = epoch + 17000000000000003 };
            var bracket = ClockSampler.Bracket(pair);
            Check(bracket.CardNs - bracket.SystemNs == -27, "epoch precision");
            pair.SystemTimeAfter100ns = epoch;
            Reject(() => ClockSampler.Bracket(pair), "negative bracket");
            Check(WindowsClockSlew.Rate(10000000, 100) == 10001000 &&
                WindowsClockSlew.Rate(10000000, -100) == 9999000, "Windows rate sign and scaling");
            var utc = new ClockServo(DisciplineTarget.Windows, 37);
            var s = new ClockObservation { CardNs = 38000001000L, SystemNs = 1000000000, Tick = hz };
            MustStop(() => utc.Update(s, hz), "unlocked PHC");
            s.Locked = true;
            MustStop(() => utc.Update(s, 2 * hz), "stale observation");
            MustStop(() => new ClockServo(DisciplineTarget.Windows, 0).Update(s, hz), "wrong UTC bias");
            utc.Update(s, hz);
            Check(utc.ErrorNs == 1000 && utc.Ppm > 0, "TAI to UTC conversion");
            MustStop(() => utc.Update(new ClockObservation { Locked = true, Ptm = true,
                Tick = 2 * hz, CardNs = s.CardNs + 1000000000, SystemNs = 2000000000 }, 2 * hz), "path change");
            var follow = new ClockServo(DisciplineTarget.Virtual, 0);
            for (int i = 1; i <= 120; i++)
            {
                long time = i * 1000000000L;
                follow.Update(new ClockObservation { SystemNs = time, CardNs = time + 37000000000L + i * 12000L,
                    Tick = i * hz }, i * hz);
                Check(Math.Abs(follow.Ppm) <= 100, "PI slew limit");
            }
            Check(Math.Abs(follow.ErrorNs) <= 2 && Math.Abs(follow.Ppm - 12) < 0.005, "PI drift tracking");
        }
    }
}
