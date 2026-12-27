// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace TimeCardControlCenter
{
    // One sample per hardware edge. Phase in ns relative to the first edge.
    public sealed class CalibrationTrace
    {
        public string Clock { get; set; }
        public List<double> PhaseNs { get; set; } = new List<double>();
        public double Ppm { get; set; }
        public double ResidualNs { get; set; }
        public double? CorrectionPpm { get; set; }
        public double? Scale { get; set; }

        internal void Fit(bool qualified)
        {
            int n = PhaseNs.Count;
            if (n < 2) return;
            double mid = (n - 1) / 2.0, mean = PhaseNs.Average(), xy = 0, xx = 0;
            for (int i = 0; i < n; i++)
            {
                xy += (i - mid) * (PhaseNs[i] - mean);
                xx += (i - mid) * (i - mid);
            }
            double slope = xy / xx;
            Ppm = slope / 1000;
            double sum = 0;
            for (int i = 0; i < n; i++)
            {
                double error = PhaseNs[i] - mean - (i - mid) * slope;
                sum += error * error;
            }
            ResidualNs = Math.Sqrt(sum / n);
            // Convert measured elapsed intervals to reference intervals.
            // This is not a servo command or a persistent clock adjustment.
            if (qualified && Math.Abs(Ppm) < 1000 && ResidualNs < 5000)
            {
                Scale = 1 / (1 + Ppm / 1e6);
                CorrectionPpm = (Scale - 1) * 1e6;
            }
        }
    }

    public sealed class CalibrationReport
    {
        public string Reference { get; set; }
        public string Target { get; set; }
        public string StartedUtc { get; set; }
        public int Seconds { get; set; }
        public int Elapsed { get; set; }
        public int Edges { get; set; }
        public int Fixes { get; set; }
        public int Pulses { get; set; }
        public int Satellites { get; set; }
        public uint AccuracyNs { get; set; }
        public uint Supervisor { get; set; }
        public int PtmPairs { get; set; }
        public double? X1MinusRootPpm { get; set; }
        public ulong MaxRttNs { get; set; }
        public string State { get; set; }
        public bool Finished { get; set; }
        public bool Restored { get; set; }
        public CalibrationTrace[] Traces { get; set; }

        internal CalibrationReport Copy() { return (CalibrationReport)MemberwiseClone(); }
        internal string Csv()
        {
            var lines = new List<string> { "start_utc,elapsed_s,clock,phase_ns,ppm,residual_rms_ns,correction_ppm,interval_scale,gnss_frames,tp_frames,ptm_pairs,pps_supervisor,restored" };
            foreach (var row in Traces)
                for (int i = 0; i < row.PhaseNs.Count; i++)
                    lines.Add(String.Format(CultureInfo.InvariantCulture,
                        "{0},{1},{2},{3:F3},{4:F9},{5:F3},{6:F9},{7:F14},{8},{9},{10},{11},{12}",
                        StartedUtc,i,row.Clock,row.PhaseNs[i],row.Ppm,row.ResidualNs,row.CorrectionPpm,row.Scale,
                        Fixes,Pulses,PtmPairs,Supervisor,Restored));
            return String.Join("\n",lines) + "\n";
        }
    }

    internal sealed class GnssCalibration
    {
        private const long Second = 1000000000L;
        private sealed class Anchor
        {
            internal long Phc;
            internal long[] Offset;
        }
        private readonly List<long> edges = new List<long>();
        private readonly List<Anchor> anchors = new List<Anchor>();
        private readonly List<byte> uart = new List<byte>();
        private readonly Stopwatch watch = new Stopwatch();
        private readonly CalibrationReport report = new CalibrationReport();
        private readonly List<double> fixes = new List<double>(), pulses = new List<double>();
        private uint? fixEpoch, pulseEpoch, sequence;
        private bool lostLock;
        private readonly string reference, target;
        private readonly bool initialize;
        private readonly int seconds;

        internal GnssCalibration(string wiwi, string x1, int duration, bool setUart)
        {
            if (duration != 60 && duration != 120 && duration != 300)
                throw new ArgumentException("Choose 60, 120 or 300 seconds.");
            reference = wiwi; target = x1; seconds = duration; initialize = setUart;
        }

        private static void Require(bool ok, string reason)
        {
            if (!ok) throw new InvalidDataException(reason);
        }
        private static long Ns(ulong secondsValue, uint ns)
        {
            Require(ns < Second, "Invalid PHC nanoseconds.");
            return checked((long)secondsValue * Second + ns);
        }
        private static long Mid(ulong start, ulong end)
        {
            Require(end >= start && end - start <= 50000, "Kernel timestamp window exceeds 5 ms.");
            // Keep FILETIME relative to Unix epoch so all nanoseconds fit Int64.
            return checked(((long)start - 116444736000000000L) * 100 + (long)(end - start) * 50);
        }
        private static long Average(long a, long b) { return a + (b - a) / 2; }

        // Optional, read-only counter. Windows wall time remains a distinct row.
        private sealed class Counter : IDisposable
        {
            [DllImport("kernel32.dll", CharSet=CharSet.Unicode)]
            private static extern SafeFileHandle CreateFile(string path, uint access, uint share,
                IntPtr security, uint open, uint flags, IntPtr template);
            [DllImport("kernel32.dll")]
            private static extern bool DeviceIoControl(SafeFileHandle file, uint code, IntPtr data,
                int length, [Out] byte[] buffer, int size, out int written, IntPtr overlapped);
            private readonly SafeFileHandle handle = CreateFile(@"\\.\TGPIO",0x80000000,3,IntPtr.Zero,3,0,IntPtr.Zero);
            private ulong hz;
            internal bool Available()
            {
                byte[] info = new byte[48]; int count;
                if (handle.IsInvalid || !DeviceIoControl(handle,0x222000,IntPtr.Zero,0,info,48,out count,IntPtr.Zero)
                    || count != 48) return false;
                hz = BitConverter.ToUInt64(info,0);
                return hz > 0;
            }
            internal long Read()
            {
                byte[] cross = new byte[32]; int count;
                Require(DeviceIoControl(handle,0x222004,IntPtr.Zero,0,cross,32,out count,IntPtr.Zero)
                    && count == 32, "TGPIO counter read failed.");
                ulong ticks = BitConverter.ToUInt64(cross,24), system = BitConverter.ToUInt64(cross,16);
                return checked((long)((decimal)ticks * Second / hz) - Mid(system,system));
            }
            public void Dispose() { handle.Dispose(); }
        }

        // Fit each direct pair independently of the Windows interpolation path.
        private ulong firstRoot, firstCard;
        private double sx, sy, sxx, sxy;
        private TimeCardPtmRaw Pair(TimeCardClient card)
        {
            var p = card.ReadPtm();
            Require(p.CardNs > 0 && p.RootNs > 0 && p.RoundTripNs > 0 &&
                p.RoundTripNs < 1000000 && p.ResponderNs <= p.RoundTripNs, "Invalid PTM response.");
            if (report.PtmPairs==0) { firstRoot=p.RootNs; firstCard=p.CardNs; }
            long dr=checked((long)(p.RootNs-firstRoot));
            long dc=checked((long)(p.CardNs-firstCard));
            double x=dr/1e9, y=(dc-dr)/1e3;
            sx+=x; sy+=y; sxx+=x*x; sxy+=x*y;
            int n=++report.PtmPairs;
            if (x>=1 && n*sxx>sx*sx) report.X1MinusRootPpm=(n*sxy-sx*sy)/(n*sxx-sx*sx);
            report.MaxRttNs = Math.Max(report.MaxRttNs,p.RoundTripNs);
            return p;
        }
        private void Sample(TimeCardClient card, TimeCardClient x1, Counter counter)
        {
            var first = x1 == null ? default(TimeCardPtmRaw) : Pair(x1);
            var offsets = new long[5];
            var x1Offsets = new long[5];
            long phc = 0;
            for (int i = 0; i < 5; i++)
            {
                var pair = card.ReadClockPair();
                long ns = Ns(pair.CardTime.Seconds,pair.CardTime.Nanoseconds);
                offsets[i] = checked(ns - Mid(pair.SystemTimeBefore100ns,pair.SystemTimeAfter100ns));
                if (i == 2) phc = ns;
                if (x1 != null)
                {
                    var other = x1.ReadClockPair();
                    x1Offsets[i] = checked(Ns(other.CardTime.Seconds,other.CardTime.Nanoseconds)
                        - Mid(other.SystemTimeBefore100ns,other.SystemTimeAfter100ns));
                }
            }
            Array.Sort(offsets);
            var times = new List<long> { 0, -offsets[2] };
            if (counter != null) times.Add(checked(counter.Read() - offsets[2]));
            if (x1 != null)
            {
                var last = Pair(x1);
                Require(last.CardNs > first.CardNs && last.RootNs > first.RootNs, "PTM did not advance.");
                // The PTM request span includes software polling. Transfer the
                // hardware root-minus-X1 offset through the shorter kernel PHC
                // brackets instead of assuming symmetric PTM call latency.
                Array.Sort(x1Offsets);
                checked
                {
                    long delta = x1Offsets[2] - offsets[2];
                    long rootMinusX1 = Average((long)first.RootNs - (long)first.CardNs,
                        (long)last.RootNs - (long)last.CardNs);
                    times.Add(delta);
                    times.Add(delta + rootMinusX1);
                }
            }
            if (anchors.Count > 0)
            {
                var prev = anchors.Last();
                Require(phc > prev.Phc && phc - prev.Phc < 2*Second, "Gap in clock sampling.");
                for (int j=1;j<times.Count;j++)
                    Require(Math.Abs(times[j]-prev.Offset[j]) < 1000000, "Clock step detected. Repeat with stable sources.");
            }
            anchors.Add(new Anchor { Phc=phc, Offset=times.ToArray() });
        }

        internal static double[] Project(long instant, long first, int index,
            long left, long right, long[] a, long[] b, long[] origin)
        {
            Require(right > left && instant >= left && instant <= right, "Unbracketed pulse.");
            double f = (double)(instant - left) / (right - left);
            var phase = new double[a.Length];
            for (int j=0;j<a.Length;j++)
                phase[j] = (instant - first - index*Second) + (a[j]-origin[j]) + f*(b[j]-a[j]);
            return phase;
        }
        private int cursor;
        private double[] baseline;
        private void Match()
        {
            while (report.Edges < edges.Count && edges[report.Edges] <= anchors.Last().Phc)
            {
                long edge = edges[report.Edges];
                while (anchors[cursor+1].Phc < edge) cursor++;
                var a = anchors[cursor]; var b = anchors[cursor+1];
                var point = Project(edge,edges[0],report.Edges,a.Phc,b.Phc,a.Offset,b.Offset,anchors[0].Offset);
                if (baseline == null) baseline = point;
                for (int j=0;j<point.Length;j++) report.Traces[j].PhaseNs.Add(point[j]-baseline[j]);
                report.Edges++;
            }
        }
        private void ReadEdges(TimeCardClient card)
        {
            var t = card.GetTimestampChannel(0);
            Require(t.IsEnabled && t.Polarity == 0 && t.Status == 0 && !t.HasQueueOverflow &&
                t.DroppedEvents == 0, "GNSS1 channel changed or reported a dropped event.");
            var batch = card.ReadTimestampEvents(0,16);
            Require(!batch.HasOverflow && batch.DroppedEvents == 0, "GNSS1 event queue overflow.");
            foreach (var e in batch.Events)
            {
                Require(e.IsValid && e.Error == 0 && (!sequence.HasValue ||
                    e.TimestampCount == unchecked(sequence.Value+1)), "Invalid or missing GNSS1 event.");
                sequence = e.TimestampCount;
                long ns = Ns(e.Seconds,e.Nanoseconds);
                if (ns < anchors[0].Phc && edges.Count == 0) continue;
                Require(edges.Count == 0 || Math.Abs(ns - edges.Last() - Second) <= 1000000,
                    "Expected uninterrupted one pulse per second. Check GNSS1 and PHC steps.");
                edges.Add(ns);
            }
        }
        private void Receiver(TimeCardClient card)
        {
            for (int i=0;i<12;i++)
            {
                var data = card.ReadUart(0,256,0).Data;
                uart.AddRange(data);
                byte cls,id; byte[] p;
                while (TimeCardClient.TryTakeUbxFrame(uart,out cls,out id,out p))
                {
                    if (cls == 1 && id == 7 && p.Length == 92)
                    {
                        uint epoch = BitConverter.ToUInt32(p,0);
                        if (!Fresh(ref fixEpoch,epoch)) continue;
                        if ((p[11]&7) != 7 || (p[21]&1) == 0 || (p[20] != 3 && p[20] != 5))
                        { lostLock = true; continue; }
                        fixes.Add(watch.Elapsed.TotalSeconds);
                        report.Fixes++; report.Satellites=p[23]; report.AccuracyNs=BitConverter.ToUInt32(p,12);
                    }
                    if (cls == 13 && id == 1 && p.Length == 16)
                    {
                        uint epoch = BitConverter.ToUInt32(p,0);
                        if (!Fresh(ref pulseEpoch,epoch)) continue;
                        if ((p[14]&0x32) != 2) { lostLock=true; continue; }
                        pulses.Add(watch.Elapsed.TotalSeconds);
                        report.Pulses++;
                    }
                }
                if (data.Length < 256) break;
            }
        }
        private static bool Fresh(ref uint? previous, uint next)
        {
            if (next >= 604800000 || previous == next ||
                (previous.HasValue && (next+604800000-previous.Value)%604800000 > 302400000)) return false;
            previous=next;
            return true;
        }
        internal static bool Covered(List<double> stamps, double duration, double tolerance)
        {
            if (stamps.Count < 2 || stamps[0] > tolerance || duration - stamps.Last() > tolerance) return false;
            for(int i=1;i<stamps.Count;i++)
                if (stamps[i]-stamps[i-1] > tolerance) return false;
            return true;
        }
        private void Publish(Action<CalibrationReport> update, bool done)
        {
            report.Elapsed=(int)watch.Elapsed.TotalSeconds;
            bool valid = !lostLock && report.Edges >= 31 && Covered(fixes,report.Elapsed,45)
                && Covered(pulses,report.Elapsed,20) && fixes.Last()-fixes[0] >= report.Elapsed*0.5;
            report.State = lostLock ? "Receiver reported an invalid fix or pulse"
                : !valid ? "Provisional · waiting for sustained GNSS evidence"
                : done ? "Complete · sampled GNSS lock" : "Measuring · sampled GNSS lock";
            if (done && !valid) report.State="Unqualified · "+(lostLock ? "receiver lock lost" : "insufficient fresh NAV-PVT or TIM-TP");
            report.Finished = done;
            var snapshot = report.Copy();
            snapshot.Traces = report.Traces.Select(t => new CalibrationTrace { Clock=t.Clock,
                PhaseNs=new List<double>(t.PhaseNs) }).ToArray();
            foreach(var t in snapshot.Traces) t.Fit(valid && done && report.Restored);
            update(snapshot);
        }
        internal void Run(CancellationToken stop, Action<CalibrationReport> update)
        {
            using (var mutex = new Mutex(false, @"Global\TimeCardStudioGnssCalibration"))
            {
                try { Require(mutex.WaitOne(0),"Another calibration is active."); }
                catch (AbandonedMutexException) { throw new IOException("Previous session interrupted. Inspect GNSS1 capture before retrying."); }
                try { Measure(stop,update); }
                finally { mutex.ReleaseMutex(); }
            }
        }
        private void Measure(CancellationToken stop, Action<CalibrationReport> update)
        {
            using (var card = new TimeCardClient(reference))
            using (var x1 = target == null ? null : new TimeCardClient(target))
            using (var counter = new Counter())
            {
                Require(card.GetCapabilities().BoardProfile == 4, "Select WiWi as the GNSS1 reference.");
                if (x1 != null) Require(x1.GetCapabilities().BoardProfile == 5,"Select an ADVA X1 PTM target.");
                bool hasCounter = counter.Available();
                var names = new List<string> { "WiWi PHC","Windows" };
                if (hasCounter) names.Add("TGPIO counter");
                if (x1 != null) names.AddRange(new[]{"X1 PHC","PCIe root"});
                report.Traces=names.Select(n=>new CalibrationTrace{Clock=n}).ToArray();
                report.Reference=reference; report.Target=target; report.Seconds=seconds;
                Require(!card.GetDisciplineLease().IsActive,"WiWi discipline is active.");
                var prior=card.GetTimestampChannel(0);
                Require(!prior.IsEnabled && prior.InterruptMask==0 && prior.Interrupt==0 && prior.QueueDepth==0 &&
                    prior.Status==0 && prior.DroppedEvents==0 && prior.HasCounters && prior.HasInterrupt,
                    "GNSS1 must be idle, healthy and have an empty event queue.");
                stop.ThrowIfCancellationRequested();
                // Probe access before arming. Exclude this burst from the run.
                Sample(card,x1,hasCounter ? counter : null);
                anchors.Clear();
                report.PtmPairs=0; report.MaxRttNs=0; sx=sy=sxx=sxy=0;
                if (initialize)
                {
                    Require(card.GetTodParser().Baud==115200,"The ToD parser is not at 115200 baud.");
                    card.ConfigureUart(0,115200);
                }
                int drained=0;
                while(card.ReadUart(0,256,0).Data.Length==256)
                    Require(++drained < 48,"GNSS receive backlog.");
                bool armed=false;
                try
                {
                    var on=card.SetTimestampChannel(0,true,0,prior.CableDelayNanoseconds,false,false);
                    armed=true;
                    Require(on.IsEnabled,"GNSS1 capture unavailable.");
                    report.StartedUtc=DateTime.UtcNow.ToString("o",CultureInfo.InvariantCulture);
                    watch.Start();
                    long next=0;
                    while (watch.ElapsedMilliseconds < seconds*1000L)
                    {
                        stop.ThrowIfCancellationRequested();
                        if (watch.ElapsedMilliseconds >= next)
                        {
                            Require(!card.GetDisciplineLease().IsActive,"Discipline started during capture.");
                            Sample(card,x1,hasCounter ? counter : null);
                            ReadEdges(card);
                            Match();
                            if (next%1000==0)
                            {
                                report.Supervisor |= card.GetPpsEngine(2).Status;
                                Publish(update,false);
                            }
                            Require(watch.Elapsed.TotalSeconds < report.Edges + 5,"GNSS1 PPS is missing or stalled.");
                            next += 500;
                        }
                        Receiver(card);
                        // Give the interrupt ring time to accumulate complete UBX
                        // bursts instead of competing with the ISR for each byte.
                        stop.WaitHandle.WaitOne(150);
                    }
                    stop.ThrowIfCancellationRequested();
                    ReadEdges(card);
                    Sample(card,x1,hasCounter ? counter : null);
                    Match();
                    Require(report.Edges >= seconds-2,"Incomplete GNSS1 capture.");
                }
                finally
                {
                    if (armed)
                    {
                        var off=card.SetTimestampChannel(0,false,prior.Polarity,prior.CableDelayNanoseconds,false,false);
                        if (off.QueueDepth>0) card.ReadTimestampEvents(0,16);
                        var restored=card.GetTimestampChannel(0);
                        report.Restored=!restored.IsEnabled && restored.Polarity==prior.Polarity &&
                            restored.CableDelayNanoseconds==prior.CableDelayNanoseconds &&
                            restored.InterruptMask==0 && restored.QueueDepth==0 && restored.DroppedEvents==0 && restored.Status==0;
                        Require(report.Restored,"Check WiWi GNSS1. Could not verify capture restoration.");
                    }
                }
                Publish(update,true);
            }
        }
    }
}
