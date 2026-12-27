// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Threading;

namespace TimeCardRemote
{
    public interface IRemoteTransport : IDisposable
    {
        Dictionary<string, object> Request(Dictionary<string, object> request);
    }
    public sealed class RemoteSSH : IRemoteTransport
    {
        private readonly Process child;
        private readonly StreamWriter input;
        private readonly Stream output;
        private readonly object gate = new object();
        private readonly StringBuilder errors = new StringBuilder();
        private int closed;
        public static string UnixQuote(string text) { return "'" + text.Replace("'", "'\\''") + "'"; }
        public static string Command(string bridge, bool control)
        {
            if (string.IsNullOrEmpty(bridge) || bridge.Length > 4096 || Regex.IsMatch(bridge, "[\\x00-\\x1f\\x7f]")) throw new ArgumentException("Invalid helper path.");
            if (Regex.IsMatch(bridge, "^[A-Za-z]:[/\\\\]"))
            {
                var script = "& '" + bridge.Replace("'", "''") + "'" + (control ? " --control" : "");
                return "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand " + Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
            }
            if (!bridge.StartsWith("/", StringComparison.Ordinal)) throw new ArgumentException("Use an absolute remote helper path.");
            return UnixQuote(bridge) + (control ? " --control" : "");
        }
        // Windows CreateProcess quoting, never cmd.exe or a local shell.
        public static string QuoteArgument(string value)
        {
            var b = new StringBuilder("\""); int slash = 0;
            foreach (char c in value)
            {
                if (c == '\\') { slash++; continue; }
                if (c == '"') b.Append('\\', slash * 2 + 1); else b.Append('\\', slash);
                slash = 0; b.Append(c);
            }
            return b.Append('\\', slash * 2).Append('"').ToString();
        }
        private readonly bool single;
        public RemoteSSH(string host, string bridge, bool control) : this(host, bridge, control, null) { }
        internal RemoteSSH(string host, string bridge, bool control, string snapshot)
        {
            single = snapshot != null;
            if (host == null || host.Length > 255 || !Regex.IsMatch(host, "^[A-Za-z0-9_][A-Za-z0-9@._:\\[\\]-]*$")) throw new ArgumentException("Enter an SSH alias or user@host, without options or shell characters.");
            var ssh = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "OpenSSH", "ssh.exe");
            if (!File.Exists(ssh)) throw new FileNotFoundException("Install Microsoft's OpenSSH Client Windows feature.", ssh);
            var command = Command(bridge, control);
            if (single)
            {
                if (control || !bridge.StartsWith("/", StringComparison.Ordinal))
                    throw new ArgumentException("Snapshot mode requires a read-only Linux helper.");
                command = "printf '%s\\n' " + UnixQuote(snapshot) + " | " + command;
            }
            var arguments = new[] { single ? "-nT" : "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2", "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "--", host, command };
            var quoted = new List<string>(); foreach (var a in arguments) quoted.Add(QuoteArgument(a));
            child = new Process { StartInfo = new ProcessStartInfo(ssh, string.Join(" ", quoted)) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = new UTF8Encoding(false) } };
            child.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (errors) { errors.AppendLine(Json.Clean(e.Data)); if (errors.Length > 16384) errors.Remove(0, errors.Length - 16384); } };
            child.Start(); child.BeginErrorReadLine(); input = new StreamWriter(child.StandardInput.BaseStream, new UTF8Encoding(false)); output = child.StandardOutput.BaseStream;
        }
        public Dictionary<string, object> Request(Dictionary<string, object> request)
        {
            lock (gate)
            {
                if (Volatile.Read(ref closed) != 0) throw new IOException("Disconnected. Reconnect explicitly.");
                try
                {
                    var serializer = Json.Serializer(); var text = serializer.Serialize(request);
                    if (Encoding.UTF8.GetByteCount(text) >= Json.RequestLimit) throw new InvalidDataException("Request exceeds limit.");
                    var operation = Task.Run(() => {
                        if (!single) { input.WriteLine(text); input.Flush(); }
                        return Json.ReadLine(output, Json.ResponseLimit);
                    });
                    if (!operation.Wait(TimeSpan.FromSeconds(35))) throw new IOException("SSH request timed out. An in-flight change may have an unknown outcome. No automatic retry.");
                    var response = serializer.DeserializeObject(operation.Result ?? "null") as Dictionary<string, object>;
                    if (response == null || Convert.ToString(Json.Value(response, "protocol")) != "1" || !(Json.Value(response, "ok") is bool)) throw new InvalidDataException("Unsupported or malformed bridge response.");
                    if (!(bool)Json.Value(response, "ok")) throw new InvalidOperationException(Json.Clean(Json.Text(response, "error")));
                    return Json.Map(Json.Value(response, "data"));
                }
                catch (InvalidOperationException) { throw; }
                catch (Exception ex)
                {
                    Dispose(); string diagnostic; lock (errors) diagnostic = errors.ToString();
                    throw new IOException(Json.Clean(ex.Message) + " " + diagnostic, ex);
                }
            }
        }
        public void Dispose()
        {
            if (Interlocked.Exchange(ref closed, 1) != 0) return;
            try { if (!child.HasExited) child.Kill(); } catch (InvalidOperationException) { }
            try { input.Close(); } catch (IOException) { } catch (ObjectDisposedException) { }
            child.Dispose();
        }
    }

    // Windows OpenSSH can block on redirected stdin in a noninteractive logon.
    // Run one read-only helper per poll. Only a numeric service ID crosses the command line.
    public sealed class LinuxSnapshotSSH : IRemoteTransport
    {
        private readonly string host, bridge;
        private readonly object gate = new object();
        private RemoteSSH active;
        private bool closed;

        public LinuxSnapshotSSH(string host, string bridge)
        {
            this.host = host; this.bridge = bridge;
        }
        public Dictionary<string, object> Request(Dictionary<string, object> request)
        {
            if (Json.Text(request, "op") != "snapshot") throw new InvalidOperationException("Monitoring only.");
            var query = Json.Object("op", "snapshot");
            if (request.ContainsKey("service"))
            {
                var id = Json.Text(request, "service");
                if (id == null || !Regex.IsMatch(id, @"\A(?:0|[1-9][0-9]{0,19})\z"))
                    throw new ArgumentException("Invalid card identity.");
                query.Add("service", id);
            }
            RemoteSSH session;
            lock (gate)
            {
                if (closed || active != null) throw new InvalidOperationException("Monitor closed or busy.");
                active = session = new RemoteSSH(host, bridge, false, Json.Serializer().Serialize(query));
            }
            try { return session.Request(query); }
            finally
            {
                session.Dispose();
                lock (gate) active = null;
            }
        }
        public void Dispose()
        {
            lock (gate) { closed = true; if (active != null) active.Dispose(); }
        }
    }
}
