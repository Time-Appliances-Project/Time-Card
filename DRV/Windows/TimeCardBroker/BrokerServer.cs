using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.Serialization.Json;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace TimeCardControlCenter
{
    internal sealed class BrokerServer : IDisposable
    {
        private readonly CancellationTokenSource cancellation = new CancellationTokenSource();
        private readonly SemaphoreSlim slots = new SemaphoreSlim(16);
        private readonly object gate = new object();
        private readonly TgpioCoordinator tgpioCoordinator = new TgpioCoordinator();
        private readonly HashSet<NamedPipeServerStream> clients = new HashSet<NamedPipeServerStream>();
        private readonly List<Task> workers = new List<Task>();
        private readonly Dictionary<string, int> sessions = new Dictionary<string, int>(StringComparer.Ordinal);
        private NamedPipeServerStream listener;
        private Task accept;

#if PACKAGED_BROKER
        private int idleSince = Environment.TickCount;
        private bool draining;

        // Commit to stopping under the same lock that admits and releases sessions.
        internal bool TryDrainIdle()
        {
            lock (gate)
            {
                if (draining || cancellation.IsCancellationRequested || clients.Count != 0 ||
                    unchecked((uint)(Environment.TickCount - idleSince)) < 6000 ||
                    listener == null || listener.IsConnected) return false;
                draining = true;
                return true;
            }
        }
#endif
        internal void Start()
        {
            listener = BrokerNative.CreateServer(BrokerProtocol.PipeName, true);
            accept = AcceptAsync();
        }
        private async Task AcceptAsync()
        {
            try
            {
                while (!cancellation.IsCancellationRequested)
                {
                    NamedPipeServerStream connected = listener;
                    await connected.WaitForConnectionAsync(cancellation.Token).ConfigureAwait(false);
                    await slots.WaitAsync(cancellation.Token).ConfigureAwait(false);
                    // Keep an instance present while sessions disconnect, preventing name takeover.
                    try { listener = BrokerNative.CreateServer(BrokerProtocol.PipeName, false); }
                    catch { connected.Dispose(); slots.Release(); throw; }
                    lock (gate)
                    {
#if PACKAGED_BROKER
                        if (draining) { connected.Dispose(); slots.Release(); return; }
#endif
                        clients.Add(connected);
                    }
                    Task worker = HandleAsync(connected);
                    lock (gate)
                    {
                        workers.RemoveAll(t => t.IsCompleted);
                        workers.Add(worker);
                    }
                }
            }
            catch (Exception ex)
            {
                if (!cancellation.IsCancellationRequested)
                {
                    System.Diagnostics.EventLog.WriteEntry(BrokerProtocol.ServiceName,
                        "Hardware broker listener stopped: " + ex.Message,
                        System.Diagnostics.EventLogEntryType.Error);
                    // A broken listener must not leave SCM reporting a healthy service.
                    Environment.Exit(1);
                }
            }
        }
        private async Task HandleAsync(NamedPipeServerStream pipe)
        {
            TimeCardClient device = null;
            TgpioSession tgpio = null;
            string sessionSid = null;
            try
            {
                BrokerAccess access = 0, tgpioAccess = 0;
                int sequence = 0;
                while (!cancellation.IsCancellationRequested)
                {
                    int[] header;
                    byte[] input;
                    using (CancellationTokenSource timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation.Token))
                    {
                        timeout.CancelAfter(sequence == 0 ? TimeSpan.FromSeconds(10) : TimeSpan.FromMinutes(3));
                        header = BrokerProtocol.DecodeHeader(await BrokerProtocol.ReadAsync(pipe, 24, timeout.Token).ConfigureAwait(false));
                        if (header[5] != 0 || header[3] != ++sequence)
                            throw new InvalidDataException("Invalid broker request sequence.");
                        input = await BrokerProtocol.ReadAsync(pipe, header[4], timeout.Token).ConfigureAwait(false);
                    }
                    if (sequence == 1)
                    {
                        string sid;
                        access = Authorize(pipe, out sid, out tgpioAccess);
                        lock (gate)
                        {
                            int used;
                            sessions.TryGetValue(sid, out used);
                            if (used >= 8) throw new IOException("Too many hardware sessions for this account.");
                            sessions[sid] = used + 1;
                            sessionSid = sid;
                        }
                    }
                    byte[] output;
                    int error = 0;
                    try
                    {
                        if (TgpioProtocol.IsOperation(header[2]))
                        {
                            Require(tgpioAccess, TgpioProtocol.Validate(header[2], input));
                            if (header[2] == TgpioProtocol.Availability)
                                output = TgpioProtocol.EncodeAvailability(TgpioHardware.Probe());
                            else if (header[2] == TgpioProtocol.Open)
                            {
                                if (tgpio != null) throw new InvalidDataException("TGPIO session already open.");
                                tgpio = new TgpioSession(tgpioCoordinator, new TgpioHardware(), tgpioAccess);
                                output = tgpio.Information();
                            }
                            else
                            {
                                if (tgpio == null) throw new InvalidDataException("Open a TGPIO session first.");
                                output = tgpio.Execute(header[2], input);
                                if (header[2] == TgpioProtocol.Close) { tgpio.Dispose(); tgpio = null; }
                            }
                        }
                        else if (header[2] == BrokerProtocol.Discover)
                        {
                            if (input.Length != 0) throw new InvalidDataException("Unexpected inventory arguments.");
                            IList<string> paths = TimeCardClient.EnumerateDevicePaths();
                            if (paths.Count > 32 || paths.Any(p => p.Length > 1024 || p.IndexOfAny(new[] { '\r', '\n', '\0' }) >= 0))
                                throw new InvalidDataException("Invalid driver inventory.");
                            output = Encoding.UTF8.GetBytes(string.Join("\n", paths));
                        }
                        else if (header[2] == BrokerProtocol.Open)
                        {
                            if (device != null || input.Length == 0 || input.Length > 4096)
                                throw new InvalidDataException("Invalid device session request.");
                            string requested = new UTF8Encoding(false, true).GetString(input);
                            string path = TimeCardClient.EnumerateDevicePaths().FirstOrDefault(
                                p => string.Equals(p, requested, StringComparison.OrdinalIgnoreCase));
                            if (path == null) throw new Win32Exception(1167, "The selected Time Card is not present.");
                            device = new TimeCardClient(path);
                            output = BitConverter.GetBytes((int)access);
                        }
                        else if (header[2] == BrokerProtocol.Oscillatord)
                        {
                            if (input.Length != 4) throw new InvalidDataException("Invalid oscillator operation.");
                            int operation = BitConverter.ToInt32(input, 0);
                            if (operation < 0 || operation > 13) throw new InvalidDataException("Unknown oscillator operation.");
                            Require(access, operation == 0 || operation == 7 ? BrokerAccess.Read :
                                operation == 1 || operation == 8 ? BrokerAccess.Maintain : BrokerAccess.Configure);
                            output = await ForwardOscillatordAsync(operation).ConfigureAwait(false);
                        }
                        else
                        {
                            if (device == null) throw new InvalidDataException("Open a Time Card session first.");
                            if (header[2] == BrokerProtocol.SetWindowsTime)
                            {
                                Require(access, BrokerAccess.Maintain);
                                if (input.Length != 0) throw new InvalidDataException("Unexpected clock arguments.");
                                output = BitConverter.GetBytes(device.SetSystemClockFromTimeCard().Ticks);
                            }
                            else
                            {
                                BrokerOperation operation = BrokerProtocol.Find(header[2]);
                                Require(access, operation.Validate(input));
                                output = device.ExecuteBrokerOperation(operation.Id, input);
                            }
                        }
                    }
                    catch (Exception ex)
                    {
                        Win32Exception win32 = ex as Win32Exception;
                        error = ex is UnauthorizedAccessException ? 5 :
                            ex is InvalidDataException || ex is ArgumentException ? 87 :
                            win32 != null && win32.NativeErrorCode > 0 ? win32.NativeErrorCode : 31;
                        string message = error == 5 ? "This Windows account is not authorized for this hardware operation. Use Time Card Hardware Setup to change operator permissions." : ex.Message;
                        output = Encoding.UTF8.GetBytes(message.Length > 1024 ? message.Substring(0, 1024) : message);
                    }
                    byte[] reply = BrokerProtocol.Header(header[2], header[3], output.Length, error);
                    using (CancellationTokenSource timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation.Token))
                    {
                        timeout.CancelAfter(TimeSpan.FromSeconds(10));
                        await pipe.WriteAsync(reply, 0, reply.Length, timeout.Token).ConfigureAwait(false);
                        if (output.Length > 0) await pipe.WriteAsync(output, 0, output.Length, timeout.Token).ConfigureAwait(false);
                    }
                }
            }
            catch (OperationCanceledException) { }
            catch (IOException) { }
            catch (ObjectDisposedException) { }
            catch (Exception ex)
            {
                System.Diagnostics.EventLog.WriteEntry(BrokerProtocol.ServiceName,
                    "Hardware session ended: " + ex.Message, System.Diagnostics.EventLogEntryType.Warning);
            }
            finally
            {
                if (device != null) device.Dispose();
                if (tgpio != null) tgpio.Dispose();
                lock (gate)
                {
                    clients.Remove(pipe);
#if PACKAGED_BROKER
                    if (clients.Count == 0) idleSince = Environment.TickCount;
#endif
                    if (sessionSid != null)
                    {
                        int remaining = sessions[sessionSid] - 1;
                        if (remaining == 0) sessions.Remove(sessionSid);
                        else sessions[sessionSid] = remaining;
                    }
                }
                pipe.Dispose(); slots.Release();
            }
        }
        internal static void Require(BrokerAccess granted, BrokerAccess required)
        {
            if ((granted & required) != required) throw new UnauthorizedAccessException();
        }
        private static BrokerAccess Authorize(NamedPipeServerStream pipe, out string authenticatedSid, out BrokerAccess tgpioAccess)
        {
            string sid = null;
            bool administrator = false;
            pipe.RunAsClient(() =>
            {
                using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                {
                    if (!identity.IsAuthenticated || identity.IsAnonymous || identity.User == null)
                        throw new UnauthorizedAccessException("Authenticated local clients are required.");
                    sid = identity.User.Value;
                    administrator = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
                }
            });
            authenticatedSid = sid;
            if (administrator)
            {
                tgpioAccess = EvaluateTgpioAccess(true, null, sid);
                return EvaluateAccess(true, null, sid);
            }
            string package = null;
            try { package = BrokerNative.ClientPackage(pipe); }
            catch (Win32Exception) { } // Identity lookup failures never grant delegated writes.
            catch (UnauthorizedAccessException) { }
            tgpioAccess = EvaluateTgpioAccess(false, package, sid);
            return EvaluateAccess(false, package, sid);
        }
        internal static BrokerAccess EvaluateAccess(bool administrator, string package, string sid)
        {
            if (administrator) return BrokerAccess.Read | BrokerAccess.Configure | BrokerAccess.Maintain;
            BrokerAccess access = BrokerAccess.Read;
            // Only the registered Store package can use delegated write permissions.
            if (!string.Equals(package, BrokerProtocol.PackageFamily, StringComparison.Ordinal))
                return access;
            if (PolicyAllows("Operators", sid)) access |= BrokerAccess.Configure;
            if (PolicyAllows("Maintainers", sid)) access |= BrokerAccess.Configure | BrokerAccess.Maintain;
            return access;
        }
        internal static BrokerAccess EvaluateTgpioAccess(bool administrator, string package, string sid)
        {
            if (administrator) return BrokerAccess.Read | BrokerAccess.Configure | BrokerAccess.Maintain;
            if (!string.Equals(package, BrokerProtocol.PackageFamily, StringComparison.Ordinal)) return BrokerAccess.Read;
            return PolicyAllows("TgpioOperators", sid) ? BrokerAccess.Read | BrokerAccess.Configure : BrokerAccess.Read;
        }
        private static bool PolicyAllows(string role, string sid)
        {
            using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\TimeCard\HardwareBroker\" + role, false))
                return key != null && key.GetValue(sid, null) is int && (int)key.GetValue(sid) == 1;
        }
        private async Task<byte[]> ForwardOscillatordAsync(int operation)
        {
            using (NamedPipeClientStream pipe = BrokerNative.ConnectVerified(
                "OcpTimeCard.Oscillatord.v1", "OcpTimeCardOscillatord"))
            using (CancellationTokenSource timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation.Token))
            {
                timeout.CancelAfter(TimeSpan.FromSeconds(30));
                byte[] request = Encoding.UTF8.GetBytes("{\"request\":" + operation.ToString(System.Globalization.CultureInfo.InvariantCulture) + "}\n");
                await pipe.WriteAsync(request, 0, request.Length, timeout.Token).ConfigureAwait(false);
                using (MemoryStream response = new MemoryStream())
                {
                    byte[] buffer = new byte[4096];
                    while (response.Length < BrokerProtocol.MaximumPayload)
                    {
                        int read = await pipe.ReadAsync(buffer, 0, Math.Min(buffer.Length,
                            BrokerProtocol.MaximumPayload - checked((int)response.Length)), timeout.Token).ConfigureAwait(false);
                        if (read == 0) return response.ToArray();
                        response.Write(buffer, 0, read);
                    }
                    throw new InvalidDataException("Oscillator response exceeds its limit.");
                }
            }
        }
        public void Dispose()
        {
            cancellation.Cancel();
            NamedPipeServerStream pending = listener;
            if (pending != null) pending.Dispose();
            lock (gate) foreach (NamedPipeServerStream pipe in clients.ToArray()) pipe.Dispose();
            if (accept != null) { try { accept.GetAwaiter().GetResult(); } catch (OperationCanceledException) { } }
            Task[] active;
            lock (gate) active = workers.ToArray();
            Task.WaitAll(active, TimeSpan.FromSeconds(120));
            cancellation.Dispose(); slots.Dispose();
        }
    }
}
