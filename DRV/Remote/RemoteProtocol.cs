// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace TimeCardRemote
{
    public static class Json
    {
        public const int RequestLimit = 131072;
        public const int ResponseLimit = 2097152;
        public static JavaScriptSerializer Serializer()
        { return new JavaScriptSerializer { MaxJsonLength = ResponseLimit, RecursionLimit = 32 }; }
        public static Dictionary<string, object> Object(params object[] pairs)
        {
            var result = new Dictionary<string, object>(StringComparer.Ordinal);
            for (int i = 0; i < pairs.Length; i += 2) result.Add((string)pairs[i], pairs[i + 1]);
            return result;
        }
        public static string Text(IDictionary<string, object> data, string key)
        { object v; return data.TryGetValue(key, out v) ? v as string : null; }
        public static object Value(IDictionary<string, object> data, string key)
        { object v; return data.TryGetValue(key, out v) ? v : null; }
        public static object[] Array(object value)
        { var a = value as IEnumerable; return a == null || value is string || value is IDictionary ? new object[0] : a.Cast<object>().ToArray(); }
        public static Dictionary<string, object> Map(object value)
        { return value as Dictionary<string, object> ?? new Dictionary<string, object>(); }
        public static string Clean(string value)
        {
            return new string((value ?? "").Select(c => char.IsControl(c) && c != '\n' && c != '\t' ||
                c >= '\u202a' && c <= '\u202e' || c >= '\u2066' && c <= '\u2069' ? ' ' : c).ToArray());
        }
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int number);
        public static Stream StandardInput()
        {
            // Windows OpenSSH supplies an overlapped named pipe. Framework
            // Console.OpenStandardInput can block after its first read in
            // WaitForAvailableConsoleInput. FileStream uses the real handle
            // without that console-specific wait (Win32-OpenSSH issue 1314).
            IntPtr handle = GetStdHandle(-10);
            try { return new FileStream(new SafeFileHandle(handle, false), FileAccess.Read, 4096, true); }
            catch (ArgumentException) { return new FileStream(new SafeFileHandle(handle, false), FileAccess.Read, 4096, false); }
        }
        public static string ReadLine(Stream stream, int limit)
        {
            using (var bytes = new MemoryStream())
            {
                for (int n; (n = stream.ReadByte()) >= 0;)
                {
                    if (bytes.Length >= limit) throw new InvalidDataException("JSON frame exceeds limit.");
                    bytes.WriteByte((byte)n);
                    if (n == 10)
                    {
                        var text = new UTF8Encoding(false, true).GetString(bytes.ToArray());
                        // Framework Process.StandardInput may emit its console
                        // encoding's preamble when AutoFlush is initialized.
                        // Accept one leading UTF-8 BOM, as the other helpers do.
                        return text.Length > 0 && text[0] == '\ufeff' ? text.Substring(1) : text;
                    }
                }
                if (bytes.Length != 0) throw new InvalidDataException("JSON frame lacks newline.");
                return null;
            }
        }
        public static void ValidateSnapshot(IDictionary<string, object> data, string selected)
        {
            if (!(Value(data, "connected") is bool)) throw new InvalidDataException("Missing connection state.");
            var cards = Array(Value(data, "cards"));
            if (!(Value(data, "cards") is IList) || cards.Length > 128) throw new InvalidDataException("Invalid card inventory.");
            var ids = new HashSet<string>(StringComparer.Ordinal);
            foreach (var item in cards)
            {
                var card = Map(item); ulong id;
                var name = Text(card, "name"); var key = Text(card, "id");
                if (!UInt64.TryParse(key, NumberStyles.None, CultureInfo.InvariantCulture, out id) ||
                    key != id.ToString(CultureInfo.InvariantCulture) || name == null || name.Length > 4096 || !ids.Add(key))
                    throw new InvalidDataException("Invalid or duplicate card identity.");
            }
            if ((bool)Value(data, "connected"))
            {
                ulong seconds; uint nanoseconds;
                var service = Text(data, "service");
                if (!ids.Contains(service ?? "") || selected != null && selected != service ||
                    !UInt64.TryParse(Text(data, "phc_seconds"), NumberStyles.None, CultureInfo.InvariantCulture, out seconds) ||
                    !UInt32.TryParse(Convert.ToString(Value(data, "phc_nanoseconds"), CultureInfo.InvariantCulture), NumberStyles.None, CultureInfo.InvariantCulture, out nanoseconds) || nanoseconds >= 1000000000)
                    throw new InvalidDataException("Card identity or timestamp mismatch. Reconnect explicitly.");
            }
        }
    }
    public sealed class RemoteChange
    {
        public string Summary, Detail;
        public Func<Dictionary<string, object>> Apply;
        public Action Dispose;
    }
    public interface ICalibrationSession
    {
        Dictionary<string, object> CalibrationStatus(bool stop);
        void EndCalibration();
    }
    public interface IRemoteHardware
    {
        IList<Dictionary<string, object>> Cards();
        Dictionary<string, object> Snapshot(string service);
        RemoteChange Prepare(string service, string action, string[] args);
    }
    public sealed class BridgeSession
    {
        private readonly IRemoteHardware hardware;
        private readonly bool control;
        private string selected, token, reviewService;
        private RemoteChange change;
        private long expires;
        public BridgeSession(IRemoteHardware hardware, bool control)
        { this.hardware = hardware; this.control = control; }
        private void Cancel(bool cleanup = true)
        {
            var previous = change; token = null; change = null; reviewService = null;
            if (cleanup && previous != null && previous.Dispose != null) previous.Dispose();
        }
        public Dictionary<string, object> Handle(Dictionary<string, object> request)
        {
            if (change != null && Stopwatch.GetTimestamp() > expires) Cancel();
            var op = Json.Text(request, "op");
            var calibration = hardware as ICalibrationSession;
            if (control && calibration != null && (op == "calibration-status" || op == "calibration-stop"))
                return calibration.CalibrationStatus(op == "calibration-stop");
            if (op == "cancel") { Cancel(); return Json.Object("cancelled", true); }
            if (op != "snapshot" && op != "prepare" && op != "apply") throw new InvalidDataException("Unknown operation.");
            var cards = hardware.Cards();
            var explicitService = Json.Text(request, "service");
            if (explicitService != null && explicitService != selected) { Cancel(); selected = explicitService; }
            if (selected == null && cards.Count == 1) selected = Json.Text(cards[0], "id");
            if (selected == null || !cards.Any(c => Json.Text(c, "id") == selected))
            {
                Cancel();
                if (op != "snapshot") throw new InvalidDataException("Select an active, unambiguous Time Card first.");
                return Json.Object("cards", cards, "connected", false, "errors", new[] { "Select a card explicitly. A missing target is never replaced automatically." });
            }
            if (op == "snapshot")
            {
                var result = hardware.Snapshot(selected);
                result["cards"] = cards; result["service"] = selected; result["connected"] = true;
                return result;
            }
            if (!control) { Cancel(); throw new InvalidDataException("Control mode is disabled on this SSH session."); }
            if (op == "apply")
            {
                var pending = change; var key = token; var target = reviewService; var deadline = expires;
                Cancel(false);
                try
                {
                    if (pending == null || key != Json.Text(request, "token") || target != selected || Stopwatch.GetTimestamp() > deadline)
                        throw new InvalidDataException("Review expired, consumed or target changed. Nothing was retried.");
                    return pending.Apply();
                }
                finally { if (pending != null && pending.Dispose != null) pending.Dispose(); }
            }
            Cancel();
            var raw = Json.Array(Json.Value(request, "args"));
            if (!(Json.Value(request, "args") is IList) || raw.Length > 8 || raw.Any(a => !(a is string) || ((string)a).Length > 160))
                throw new InvalidDataException("Invalid action arguments.");
            var action = Json.Text(request, "action");
            change = hardware.Prepare(selected, action, raw.Cast<string>().ToArray());
            using (var rng = RandomNumberGenerator.Create()) { var bytes = new byte[32]; rng.GetBytes(bytes); token = Convert.ToBase64String(bytes); }
            reviewService = selected; expires = Stopwatch.GetTimestamp() + 120L * Stopwatch.Frequency;
            return Json.Object("review", Json.Object("token", token, "service", selected, "expires_seconds", 120,
                "summary", change.Summary, "detail", change.Detail, "page", "timing"));
        }
        public static void Run(IRemoteHardware hardware, bool control)
        {
            var session = new BridgeSession(hardware, control); var serializer = Json.Serializer();
            var input = Json.StandardInput();
            using (var output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true })
            try { while (true)
            {
                string line;
                try { line = Json.ReadLine(input, Json.RequestLimit); }
                catch (Exception ex) { output.WriteLine(serializer.Serialize(Json.Object("protocol", 1, "ok", false, "error", Json.Clean(ex.Message)))); break; }
                if (line == null) break;
                Dictionary<string, object> response;
                try
                {
                    var request = serializer.DeserializeObject(line) as Dictionary<string, object>;
                    if (request == null) throw new InvalidDataException("Expected JSON object.");
                    response = Json.Object("protocol", 1, "ok", true, "data", session.Handle(request));
                }
                catch (Exception ex) { response = Json.Object("protocol", 1, "ok", false, "error", Json.Clean(ex.Message)); }
                var encoded = serializer.Serialize(response);
                if (Encoding.UTF8.GetByteCount(encoded) >= Json.ResponseLimit) throw new InvalidDataException("Response exceeds limit.");
                output.WriteLine(encoded);
            } } finally
            {
                session.Cancel();
                var calibration = hardware as ICalibrationSession;
                if (calibration != null) calibration.EndCalibration();
            }
        }
    }
}
