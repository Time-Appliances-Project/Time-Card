// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using TimeCardRemote;

[assembly: AssemblyTitle("Time Card Remote Bridge")]
[assembly: AssemblyCompany("Ahmad Byagowi")]
[assembly: AssemblyProduct("Time Card Control Center")]
[assembly: AssemblyVersion("1.54.1.0")]
[assembly: AssemblyFileVersion("1.54.1.0")]
namespace TimeCardControlCenter
{
    internal sealed class WindowsRemoteHardware : IRemoteHardware, ICalibrationSession
    {
        private static readonly string[] Sources = { "None", "Time-of-Day / GNSS", "IRIG-B", "External PPS", "PTP", "RTC", "DCF77" };
        private static string Id(string path)
        {
            using (var hash = SHA256.Create())
            {
                var bytes = hash.ComputeHash(Encoding.UTF8.GetBytes(path.ToUpperInvariant()));
                return BitConverter.ToUInt64(bytes, 0).ToString(CultureInfo.InvariantCulture);
            }
        }
        private static IList<TimeCardDeviceDescriptor> Devices() { return TimeCardClient.EnumerateDevices(); }
        private static TimeCardDeviceDescriptor Find(string service)
        {
            var matches = Devices().Where(d => Id(d.DevicePath) == service).ToList();
            if (matches.Count != 1) throw new IOException("Selected card is missing or ambiguous. No fallback was selected.");
            return matches[0];
        }
        public IList<Dictionary<string, object>> Cards()
        {
            return Devices().Select(d => Json.Object("id", Id(d.DevicePath), "name", d.DisplayName,
                "serial", d.SerialNumber, "accessible", d.IsAccessible, "error", d.Error)).ToList();
        }
        private static string Ns(DateTime time)
        { return checked((time.Ticks - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).Ticks) * 100L).ToString(CultureInfo.InvariantCulture); }
        private static Dictionary<string, object> Sma(SmaConnectorState s)
        {
            return Json.Object("connector", s.Connector, "direction", s.Direction.ToString().ToLowerInvariant(),
                "function", s.Function, "function_name", "0x" + s.Function.ToString("x4", CultureInfo.InvariantCulture),
                "fixed_direction", s.IsDirectionFixed, "present", s.IsPresent, "disabled", s.IsDisabled);
        }
        private static Dictionary<string, object> Frequency(FrequencyCounterState f)
        {
            return Json.Object("counter", f.Counter, "integrationSeconds", f.IntegrationSeconds,
                "measurement_hz", f.IsValid && !f.HasError && !f.HasOverrun ? (object)f.FrequencyHz : null,
                "state", f.HasError ? "error" : f.HasOverrun ? "overrun" : !f.IsEnabled ? "disabled" : f.IsValid ? "valid" : "waiting",
                "control", f.Control, "status", f.Status);
        }
        public Dictionary<string, object> Snapshot(string service)
        {
            var descriptor = Find(service);
            using (var card = new TimeCardClient(descriptor.DevicePath))
            {
                var s = card.GetSnapshot(); var c = card.GetCapabilities();
                var errors = new List<string>(); var sma = new List<object>(); var counters = new List<object>();
                bool editableSma = false;
                bool standard = c.BoardProfile == 1 || c.BoardProfile == 3 || c.BoardProfile == 4;
                var capabilities = new List<string> { "clock-read", "cross-timestamp" };
                var actions = new List<string>();
                for (uint i = 1; !s.IsAdva && i <= 4; i++)
                {
                    try { var route = card.GetSmaConnector(i); if (route.IsPresent) { sma.Add(Sma(route)); editableSma |= !route.IsDirectionFixed; } }
                    catch (Exception ex) { errors.Add("SMA " + i + ": " + ex.Message); }
                    if (!standard) continue;
                    try { var f = card.GetFrequencyCounter(i); if (f.IsPresent) counters.Add(Frequency(f)); }
                    catch (Exception ex) { errors.Add("Frequency " + i + ": " + ex.Message); }
                }
                if (sma.Count > 0) capabilities.Add("SMA");
                if (editableSma) actions.Add("sma");
                if (counters.Count > 0) { capabilities.Add("Frequency"); actions.Add("frequency"); }
                if (standard) { capabilities.Add("clock-source"); actions.Add("source"); }
                return Json.Object("platform", "windows", "bridge_build", 1, "features", new[] { "cross-platform-v1", "gnss-calibration-v1" },
                    "adva", s.IsAdva ? Json.Object("model", c.BoardName,
                        "pci_id", c.BoardProfile == 5 ? "ad5a:0410" : "ad5a:0420",
                        "ptm", Json.Object("state", s.AdvaPtm), "pps", Json.Object("state", s.AdvaPps)) : null,
                    "board", c.BoardName, "board_profile", c.BoardProfile, "pci", descriptor.DevicePath,
                    "serial", descriptor.SerialNumber, "abi", s.AbiVersion, "driver", s.DriverVersion,
                    "layout", s.Layout, "capabilities", capabilities, "actions", actions,
                    "phc_seconds", s.RawCardSeconds.ToString(CultureInfo.InvariantCulture), "phc_nanoseconds", s.RawCardNanoseconds,
                    "system_before_ns", Ns(s.SystemTimeBeforeUtc), "system_after_ns", Ns(s.SystemTimeAfterUtc),
                    "sample_window_ns", s.SamplingWindowNanoseconds, "clock_sync", s.ClockStatus == UInt32.MaxValue ? null : (object)s.IsClockSynchronized,
                    "clock_version", s.ClockVersion, "tod_version", "0x" + s.TodVersion.ToString("x8", CultureInfo.InvariantCulture),
                    "clock", Json.Object("source", s.ClockSource, "name", s.ClockSource < Sources.Length ? Sources[s.ClockSource] : "Optional source",
                        "active", s.ClockSource < Sources.Length ? Sources[s.ClockSource] : "Optional source",
                        "sources", !standard ? new object[0] : Sources.Select((name, i) => Json.Object("id", i, "name", name)).ToArray()),
                    "utc_offset", s.TodTelemetryAvailable ? (object)(s.UtcStatus & 255) : null,
                    "utc_offset_valid", s.TodTelemetryAvailable ? (object)((s.UtcStatus & 256) != 0) : null,
                    "leap_valid", s.TodTelemetryAvailable ? (object)((s.UtcStatus & 65536) != 0) : null,
                    "gnss_fix", s.GnssFix, "gnss_telemetry", s.GnssTelemetryAvailable,
                    "satellites_seen", s.GnssTelemetryAvailable && s.SatelliteDataValid ? (object)s.SeenSatellites : null,
                    "satellites_locked", s.GnssTelemetryAvailable && s.SatelliteDataValid ? (object)s.LockedSatellites : null,
                    "sma", sma, "frequency", counters, "serial_ports", new object[0], "errors", errors,
                    "time_qualification", "Raw hardware PHC. UTC/TAI epoch unqualified. Host sampling window excludes SSH transport latency. No host-clock steering.");
            }
        }
        private static uint Number(string[] args, int index, uint maximum)
        {
            uint value; var text = args[index]; bool hex = text.StartsWith("0x", StringComparison.Ordinal);
            if (!UInt32.TryParse(hex ? text.Substring(2) : text, hex ? NumberStyles.AllowHexSpecifier : NumberStyles.None,
                CultureInfo.InvariantCulture, out value) || value > maximum) throw new ArgumentException("Invalid numeric argument.");
            return value;
        }
        private static string Baseline(TimeCardClient card, string action, uint channel)
        {
            if (action == "source") return card.GetSnapshot().ClockSource.ToString(CultureInfo.InvariantCulture);
            if (action == "frequency") return card.GetFrequencyCounter(channel).IntegrationSeconds.ToString(CultureInfo.InvariantCulture);
            var s = card.GetSmaConnector(channel);
            return s.Direction + ":" + s.Function.ToString(CultureInfo.InvariantCulture);
        }
        private CancellationTokenSource stop;
        private Task worker;
        private volatile CalibrationReport progress;

        public Dictionary<string,object> CalibrationStatus(bool cancel)
        {
            if (worker == null) throw new InvalidOperationException("No calibration in this session.");
            if (cancel) stop.Cancel();
            if (worker.IsFaulted) throw worker.Exception.GetBaseException();
            return Json.Object("report",progress,"cancelled",worker.IsCanceled);
        }
        public void EndCalibration()
        {
            if (worker == null) return;
            stop.Cancel();
            try { worker.GetAwaiter().GetResult(); }
            catch (OperationCanceledException) { }
            finally { stop.Dispose(); }
        }
        private RemoteChange ReviewCalibration(TimeCardDeviceDescriptor reference, string[] args)
        {
            if (worker != null || args.Length != 3 || reference.BoardName != "WiWi Time Card" ||
                (args[2] != "keep" && args[2] != "115200"))
                throw new ArgumentException("Select WiWi and start a new calibration session.");
            var target = args[0]=="none" ? null : Find(args[0]);
            if (target != null && target.BoardName != "ADVA Time Card X1")
                throw new ArgumentException("PTM target must be ADVA X1.");
            int duration = (int)Number(args,1,300);
            var test = new GnssCalibration(reference.DevicePath,target == null ? null : target.DevicePath,
                duration,args[2]=="115200");
            return new RemoteChange {
                Summary = "Measure GNSS1 PPS for " + duration + " seconds",
                Detail = reference.DisplayName + (target==null ? "" : " + " + target.DisplayName) +
                    ". Temporarily enable idle GNSS1 capture and consume receiver data." +
                    (args[2]=="115200" ? " Leave host UART at 115200 baud." : "") + " No clock writes.",
                Apply = () => {
                    stop = new CancellationTokenSource();
                    worker = Task.Run(()=>test.Run(stop.Token,r=>progress=r),stop.Token);
                    return Json.Object("started",true);
                }
            };
        }
        public RemoteChange Prepare(string service, string action, string[] args)
        {
            if (action=="gnss-calibration") return ReviewCalibration(Find(service),args);
            if (worker != null && !worker.IsCompleted) throw new InvalidOperationException("Calibration is active.");
            var descriptor = Find(service); uint channel = 0, value; SmaDirection direction = SmaDirection.Input;
            if (action == "source" && args.Length == 1) value = Number(args, 0, 6);
            else if (action == "frequency" && args.Length == 2) { channel = Number(args, 0, 4); value = Number(args, 1, 255); }
            else if (action == "sma" && args.Length == 3)
            {
                channel = Number(args, 0, 4); value = Number(args, 2, 65535);
                if (args[1] == "output") direction = SmaDirection.Output;
                else if (args[1] == "disabled") direction = SmaDirection.Disabled;
                else if (args[1] != "input") throw new ArgumentException("Direction must be input, output or disabled.");
            }
            else throw new ArgumentException("Unsupported action or wrong argument count. Flash, EEPROM and host-clock writes are not exposed.");
            if (action != "source" && channel == 0) throw new ArgumentException("Channel must be 1 to 4.");
            string baseline; var prepared = new TimeCardClient(descriptor.DevicePath);
            try
            {
                if (prepared.GetCapabilities().BoardProfile >= 5) throw new ArgumentException("ADVA monitoring is read-only.");
                if (action == "source" && prepared.GetCapabilities().BoardProfile == 2) throw new ArgumentException("Clock-source configuration is unavailable on ART.");
                baseline = Baseline(prepared, action, channel);
                if (action == "sma" && prepared.GetSmaConnector(channel).IsDirectionFixed) throw new ArgumentException("This SMA route has a fixed direction.");
            }
            catch { prepared.Dispose(); throw; }
            return new RemoteChange { Summary = action + " on " + descriptor.DisplayName + ": " + string.Join(", ", args),
                Detail = "Changes hardware immediately. Disconnect external sources before selecting an output. Target and current setting are rechecked before applying once. No automatic retry.",
                Dispose = prepared.Dispose,
                Apply = () => {
                    var current = Find(service);
                    if (current.DevicePath != descriptor.DevicePath || current.SerialNumber != descriptor.SerialNumber) throw new IOException("Card identity changed.");
                    var card = prepared;
                    {
                        if (Baseline(card, action, channel) != baseline) throw new IOException("Hardware changed since review. Prepare again.");
                        if (action == "source") card.SetClockSource(value);
                        else if (action == "frequency") card.SetFrequencyCounter(channel, value);
                        else card.SetSmaConnector(channel, direction, value);
                        return Snapshot(service);
                    }
                } };
        }
        private static int Main(string[] args)
        {
            if (args.Any(a => a != "--control")) { Console.Error.WriteLine("Usage: TimeCardRemoteBridge.exe [--control]"); return 2; }
            try { BridgeSession.Run(new WindowsRemoteHardware(), args.Contains("--control")); return 0; }
            catch (Exception ex) { Console.Error.WriteLine(Json.Clean(ex.Message)); return 1; }
        }
    }
}
