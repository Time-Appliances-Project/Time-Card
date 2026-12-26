// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.IO;
using System.Diagnostics;
using System.Reflection;
using TimeCardRemote;
internal sealed class RemoteTests
{
    private sealed class Hardware : IRemoteHardware
    {
        internal bool Removed; internal int Writes, Disposals;
        public IList<Dictionary<string, object>> Cards() { return new[] { Json.Object("id", Removed ? "43" : "42", "name", "test card") }; }
        public Dictionary<string, object> Snapshot(string id) { return Json.Object("phc_seconds", "1796799999", "phc_nanoseconds", 123456789); }
        public RemoteChange Prepare(string service, string action, string[] args)
        { if (action != "source") throw new ArgumentException("unsupported"); return new RemoteChange { Summary = "test", Detail = "test", Apply = () => { Writes++; return Json.Object("done", true); }, Dispose = () => Disposals++ }; }
    }
    private static void Assert(bool valid, string message) { if (!valid) throw new Exception(message); }
    private static void Reject(Action action, string label) { try { action(); } catch (Exception) { return; } throw new Exception("Accepted " + label); }
    private static int Main(string[] args)
    {
        if (args.Length == 1 && args[0] == "--stdio") { BridgeSession.Run(new Hardware(), false); return 0; }
        try
        {
            var hardware = new Hardware(); var session = new BridgeSession(hardware, true);
            var snapshot = session.Handle(Json.Object("op", "snapshot")); Json.ValidateSnapshot(snapshot, null);
            Assert(Json.Text(snapshot, "service") == "42", "single-card discovery");
            var review = Json.Map(Json.Value(session.Handle(Json.Object("op", "prepare", "service", "42", "action", "source", "args", new[] { "3" })), "review"));
            Assert(hardware.Writes == 0, "prepare performed a write");
            var request = Json.Object("op", "apply", "service", "42", "token", Json.Text(review, "token"));
            session.Handle(request); Assert(hardware.Writes == 1, "apply not executed exactly once");
            Reject(() => session.Handle(request), "replayed token"); Assert(hardware.Writes == 1, "replay wrote");
            Assert(hardware.Disposals == 1, "Applied review retained its handle");
            session.Handle(Json.Object("op", "prepare", "action", "source", "args", new[] { "3" }));
            typeof(BridgeSession).GetField("expires", BindingFlags.NonPublic | BindingFlags.Instance).SetValue(session, 0L);
            session.Handle(Json.Object("op", "snapshot")); Assert(hardware.Disposals == 2, "Expired review retained its handle after refresh");
            hardware.Removed = true; var missing = session.Handle(Json.Object("op", "snapshot"));
            Assert((bool)Json.Value(missing, "connected") == false, "silently retargeted missing card");
            Reject(() => session.Handle(Json.Object("op", "shell", "args", new[] { "whoami" })), "arbitrary operation");
            var readOnly = new BridgeSession(new Hardware(), false);
            Reject(() => readOnly.Handle(Json.Object("op", "prepare", "action", "source", "args", new[] { "3" })), "read-only write");
            snapshot["phc_nanoseconds"] = 1000000000; Reject(() => Json.ValidateSnapshot(snapshot, "42"), "invalid nanoseconds");
            Assert(RemoteSSH.Command("/tmp/a'b", false) == "'/tmp/a'\\''b'", "Unix quoting");
            Assert(RemoteSSH.Command("C:/Program Files/Time Card/a'b.exe", false).Contains("-EncodedCommand"), "Windows helper command");
            using (var monitor = new LinuxSnapshotSSH("unused", "/bridge"))
            {
                Reject(() => monitor.Request(Json.Object("op", "apply")), "monitor writes");
                Reject(() => monitor.Request(Json.Object("op", "snapshot", "service", "42'")), "monitor malformed service");
                Reject(() => monitor.Request(Json.Object("op", "snapshot", "service", "42\n")), "monitor multiline service");
            }
            Reject(() => RemoteSSH.Command("relative/path", false), "relative helper");
            Reject(() => RemoteSSH.Command("/tmp/helper\nother", false), "helper injection");
            {
                var bytes = System.Text.Encoding.UTF8.GetPreamble();
                var body = System.Text.Encoding.UTF8.GetBytes("{\"op\":\"cancel\"}\n");
                var frame = new byte[bytes.Length + body.Length]; bytes.CopyTo(frame, 0); body.CopyTo(frame, bytes.Length);
                using (var data = new MemoryStream(frame)) Assert(Json.ReadLine(data, 128).StartsWith("{"), "UTF-8 preamble interoperability");
            }
            using (var truncated = new MemoryStream(System.Text.Encoding.UTF8.GetBytes("{}"))) Reject(() => Json.ReadLine(truncated, 128), "unterminated frame");
            using (var child = Process.Start(new ProcessStartInfo(Assembly.GetExecutingAssembly().Location, "--stdio") {
                UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, CreateNoWindow = true }))
            {
                try
                {
                    var writer = new StreamWriter(child.StandardInput.BaseStream, new System.Text.UTF8Encoding(false)) { AutoFlush = true };
                    for (int i = 0; i < 3; i++)
                    {
                        writer.WriteLine("{\"op\":\"cancel\"}");
                        var read = child.StandardOutput.ReadLineAsync();
                        Assert(read.Wait(3000) && read.Result != null && read.Result.Contains("cancelled"), "persistent redirected input failed: " + (read.IsCompleted ? read.Result : "timeout"));
                    }
                    writer.Close(); Assert(child.WaitForExit(3000) && child.ExitCode == 0, "bridge EOF cleanup");
                }
                finally { if (!child.HasExited) child.Kill(); }
            }
            Console.WriteLine("Remote protocol tests passed: identity, nanoseconds, authorization, review replay, no retarget, framing and shell quoting."); return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
}
