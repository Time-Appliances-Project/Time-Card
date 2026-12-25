using System;
using System.ComponentModel;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32.SafeHandles;
using Microsoft.Win32;

namespace TimeCardControlCenter
{
    internal static partial class Tests
    {
        private static int count;
        private static void Check(bool value, string name)
        { if (!value) throw new Exception("FAIL: " + name); count++; }
        private static void Reject(Action action, string name)
        { try { action(); } catch (InvalidDataException) { count++; return; } throw new Exception("Accepted: " + name); }
        private static void Denied(Action action, string name)
        { try { action(); } catch (Win32Exception ex) { Check(ex.NativeErrorCode == 5, name); return; } throw new Exception("Authorized: " + name); }
        private static void CheckResumeHint()
        {
            var entry = new DateTime(2026, 12, 24, 6, 58, 25, DateTimeKind.Utc);
            const string xml = "<Event><EventData><Data Name='EffectiveState'>5</Data>" +
                "<Data Name='WakeTime'>2026-12-24T06:58:25.7021974Z</Data>" +
                "<Data Name='WakeDuration'>31199</Data><Data Name='HiberReadDuration'>930</Data>" +
                "<Data Name='BiosInitDuration'>79488</Data></EventData></Event>";
            Check(TgpioHardware.ResumeHint(xml, 2, entry).SequenceEqual(
                TgpioProtocol.Words(2, 79488, 31199, 930)), "W890 S4 hint fields");
            Check(TgpioHardware.ResumeHint(xml, 2, entry.AddSeconds(5)) == null, "old wake event");
            Check(TgpioHardware.ResumeHint(xml.Replace(">5<", ">4<"), 2, entry) == null, "wrong state");
            Check(TgpioHardware.ResumeHint(xml.Replace("930", "-1"), 2, entry) == null, "bad duration");
            Check(TgpioHardware.ResumeHint(xml.Replace("WakeDuration", "BiosInitDuration"), 2, entry) == null,
                  "ambiguous wake event");
        }

        private static void CheckAtomicTelemetry()
        {
            Check(TimeCardClient.Sa53ReadFrame("device?", "#01") == "{device?#01|05}", "C3 identify");
            Check(TimeCardClient.Sa53ReadFrame("get,Locked", "#02") == "{get#02,Locked|51}", "C3 parameter tag");
            Check(TimeCardClient.ParseSa53ReadFrame("#01=sa5x|40", "#01") == "sa5x", "C3 identity");
            Check(TimeCardClient.ParseSa53ReadFrame("#02=1|2D", "#02") == "1", "C3 lock");
            Check(TimeCardClient.ParseSa53ReadFrame("#02=1|2D", "#03") == null, "C3 stale reply");
            Reject(() => TimeCardClient.ParseSa53ReadFrame("#01=sa05x|40", "#01"), "extra UART byte");
            Reject(() => TimeCardClient.ParseSa53ReadFrame("#02=0|2D", "#02"), "bad checksum");
            Reject(() => TimeCardClient.ParseSa53ReadFrame("#02=1", "#02"), "no checksum");
            try
            {
                TimeCardClient.ParseSa53ReadFrame("#04!100|37", "#04");
                throw new Exception("C3 error treated as telemetry");
            }
            catch (TimeCardClient.Sa53ReadRejected ex) { Check(ex.Code == "100", "optional counter rejection"); }

            var late = new Mro50Status(new TimeCardMro50StatusRaw { Flags = 17, CoarseAdjustment = 2450 });
            var valid = new Mro50Status(new TimeCardMro50StatusRaw { Flags = 25, FineAdjustment = 2450, CoarseAdjustment = 4186543 });
            int calls = 0;
            Check(TimeCardClient.ReadMro50Display(() => ++calls == 1 ? late : valid) == valid &&
                  calls == 2, "mRO-50 incomplete pair retried as one snapshot");
            Reject(() => TimeCardClient.ReadMro50Display(() => late), "mRO-50 delayed fine reply");
        }

        private static void Main(string[] args)
        {
            if (args.Length == 2) { Limited(args[0], args[1]); return; }
            CheckResumeHint();
            Check(BrokerProtocol.Operations.Length == 62, "all ABI operations classified");
            foreach (BrokerOperation operation in BrokerProtocol.Operations)
            {
                Check(BrokerProtocol.FindCode(operation.Code) == operation, "unique canonical command");
                Check(operation.OutputSize >= 0 && operation.OutputSize <= BrokerProtocol.MaximumPayload, "bounded output");
                Reject(() => operation.Validate(new byte[operation.InputSize < 0 ? 0 : operation.InputSize + 1]), "malformed " + operation.Name);
            }
            Reject(() => BrokerProtocol.Find(999), "unknown operation");
            Reject(() => BrokerProtocol.FindCode(0xffffffff), "arbitrary IOCTL");
            Reject(() => BrokerProtocol.Header(1, 1, 65537, 0), "oversize frame");
            Reject(() => BrokerProtocol.Header(1, 0, 0, 0), "zero sequence");
            byte[] frame = BrokerProtocol.Header(2, 3, 4, 0);
            Check(BrokerProtocol.DecodeHeader(frame)[3] == 3, "frame round trip");
            frame[0] ^= 1; Reject(() => BrokerProtocol.DecodeHeader(frame), "bad magic");
            frame = BrokerProtocol.Header(2, 3, 4, 0); frame[4] = 2;
            Reject(() => BrokerProtocol.DecodeHeader(frame), "unknown protocol");
            byte[] query = new byte[BrokerProtocol.Find(7).InputSize];
            Buffer.BlockCopy(BitConverter.GetBytes(query.Length), 0, query, 0, 4);
            Check(BrokerProtocol.Find(7).Validate(query) == BrokerAccess.Read, "hierarchy query read only");
            query[8] = 1; Reject(() => BrokerProtocol.Find(7).Validate(query), "query side effects");
            try { BrokerServer.Require(BrokerAccess.Read, BrokerAccess.Configure); throw new Exception("read authorized write"); }
            catch (UnauthorizedAccessException) { count++; }
            Check(BrokerProtocol.Find(23).Access == BrokerAccess.Maintain, "flash restricted");
            using (MemoryStream shortInput = new MemoryStream(new byte[2]))
            {
                try { BrokerProtocol.ReadAsync(shortInput, 3, System.Threading.CancellationToken.None).GetAwaiter().GetResult(); throw new Exception("partial frame accepted"); }
                catch (EndOfStreamException) { count++; }
            }
            Check(BrokerNative.IsInstalledAppImage(@"D:\WindowsApps\Package", @"D:\WindowsApps\Package\TimeCardControlCenter.exe"), "installed app image on another volume");
            Check(!BrokerNative.IsInstalledAppImage(@"C:\WindowsApps\Package", @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"), "inherited package identity is insufficient");
            Check(!BrokerNative.IsInstalledAppImage(@"C:\WindowsApps\Package", @"C:\Users\User\TimeCardControlCenter.exe"), "copied executable rejected");
            using (var stoppedService = (HardwareBrokerService)Activator.CreateInstance(typeof(HardwareBrokerService), true))
                typeof(HardwareBrokerService).GetMethod("OnShutdown", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic).Invoke(stoppedService, null);
            count++; // Shutdown must not call RequestAdditionalTime outside a pending SCM operation.
            CheckClientSchemas();
            CheckClocks();
            CheckAtomicTelemetry();
            if (args.Length == 1 && args[0] == "--offline")
            {
                Console.WriteLine("PASS {0} offline broker checks", count);
                return;
            }
            string sid = WindowsIdentity.GetCurrent().User.Value;
            const string policy = @"SOFTWARE\TimeCard\HardwareBroker";
            // The integration fixture owns a disposable machine policy.
            // Never enter its cleanup scope on a configured workstation.
            using (RegistryKey existing = Registry.LocalMachine.OpenSubKey(policy))
                if (existing != null)
                    throw new InvalidOperationException("Existing hardware policy. Use --offline or a clean test VM.");
            try
            {
                Check(BrokerServer.EvaluateAccess(false, BrokerProtocol.PackageFamily, sid) == BrokerAccess.Read, "missing grant is read only");
                using (RegistryKey key = Registry.LocalMachine.CreateSubKey(policy + @"\Operators")) key.SetValue(sid, 1, RegistryValueKind.DWord);
                Check(BrokerServer.EvaluateAccess(false, "Unrelated.Package", sid) == BrokerAccess.Read, "wrong package cannot use grant");
                Check(BrokerServer.EvaluateAccess(false, BrokerProtocol.PackageFamily, sid) == (BrokerAccess.Read | BrokerAccess.Configure), "authorized Store operator");
                Check(BrokerServer.EvaluateTgpioAccess(false, BrokerProtocol.PackageFamily, sid) == BrokerAccess.Read, "Time Card grant does not grant motherboard configuration");
                using (RegistryKey key = Registry.LocalMachine.CreateSubKey(policy + @"\TgpioOperators")) key.SetValue(sid, 1, RegistryValueKind.DWord);
                Check(BrokerServer.EvaluateTgpioAccess(false, BrokerProtocol.PackageFamily, sid) == (BrokerAccess.Read | BrokerAccess.Configure), "explicit TGPIO operator");
                Check(BrokerServer.EvaluateTgpioAccess(false, "Unrelated.Package", sid) == BrokerAccess.Read, "TGPIO delegation requires installed Store identity");
                using (RegistryKey key = Registry.LocalMachine.CreateSubKey(policy + @"\Maintainers")) key.SetValue(sid, 1, RegistryValueKind.DWord);
                Check(BrokerServer.EvaluateAccess(false, BrokerProtocol.PackageFamily, sid) == (BrokerAccess.Read | BrokerAccess.Configure | BrokerAccess.Maintain), "authorized Store maintainer");
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(policy + @"\Operators", true)) key.SetValue(sid, 2, RegistryValueKind.DWord);
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(policy + @"\Maintainers", true)) key.DeleteValue(sid);
                Check(BrokerServer.EvaluateAccess(false, BrokerProtocol.PackageFamily, sid) == BrokerAccess.Read, "invalid grant fails closed");
                Check(BrokerServer.EvaluateAccess(true, null, sid) == (BrokerAccess.Read | BrokerAccess.Configure | BrokerAccess.Maintain), "elevated administrator");
            }
            finally { Registry.LocalMachine.DeleteSubKeyTree(policy, false); }
            // Real service, with the same SCM PID validation used by the app.
            using (BrokerConnection service = new BrokerConnection())
            {
                Check(service.Request(BrokerProtocol.Discover, null).Length <= BrokerProtocol.MaximumPayload, "service discovery");
                TgpioAvailability platform = TgpioProtocol.DecodeAvailability(service.Request(TgpioProtocol.Availability, null));
                Check(!platform.Ready && !platform.Supported, "unverified runner disables motherboard controls without a driver open");
                try { service.Request(999, null); throw new Exception("unknown service command accepted"); }
                catch (Win32Exception ex) { Check(ex.NativeErrorCode == 87, "unknown service command rejected"); }
                Check(service.Request(BrokerProtocol.Discover, null) != null, "session survives rejected request");
            }
            try { using (var spoof = BrokerNative.ConnectVerified(BrokerProtocol.PipeName, "EventLog")) { throw new Exception("wrong service identity accepted"); } }
            catch (UnauthorizedAccessException) { count++; }
            using (var malformed = BrokerNative.ConnectVerified(BrokerProtocol.PipeName, BrokerProtocol.ServiceName))
            {
                byte[] oversized = BrokerProtocol.Header(BrokerProtocol.Discover, 1, 0, 0);
                Buffer.BlockCopy(BitConverter.GetBytes(BrokerProtocol.MaximumPayload + 1), 0, oversized, 16, 4);
                malformed.Write(oversized, 0, oversized.Length);
                byte[] response = new byte[24];
                try { Check(malformed.ReadAsync(response, 0, response.Length).GetAwaiter().GetResult() == 0, "oversize request closed"); }
                catch (IOException) { count++; }
            }
            // First-instance ownership must prevent another server from claiming the name.
            try { using (var spoof = BrokerNative.CreateServer(BrokerProtocol.PipeName, true)) { throw new Exception("namespace takeover"); } }
            catch (Win32Exception ex) { Check(ex.NativeErrorCode == 5, "first pipe instance protected"); }
            Console.WriteLine("PASS: " + count + " broker protocol and service checks");
        }
        private sealed class Recorded : Exception { }
        private sealed class RecordingTransport : ITimeCardTransport
        {
            internal int Expected;
            internal BrokerAccess Required;
            public BrokerAccess Access { get { return BrokerAccess.Read | BrokerAccess.Configure | BrokerAccess.Maintain; } }
            public byte[] Call(uint code, byte[] input, int size)
            {
                BrokerOperation operation = BrokerProtocol.FindCode(code);
                Check(operation.Id == Expected, "client operation identity");
                Check(operation.OutputSize == size, "client response schema " + operation.Name);
                Check(operation.Validate(input) == Required, "client request schema " + operation.Name);
                throw new Recorded();
            }
            public byte[] Request(int id, byte[] input) { throw new NotSupportedException(); }
            public void Dispose() { }
        }
        private static void CheckClientSchemas()
        {
            var transport = new RecordingTransport();
            using (var client = new TimeCardClient("schema-test", transport))
            {
                Action<int, BrokerAccess, Action> verify = (id, required, call) => {
                    transport.Expected = id; transport.Required = required;
                    try { call(); } catch (Recorded) { return; }
                    throw new Exception("Client did not use typed transport: " + id);
                };
                BrokerAccess read = BrokerAccess.Read, configure = BrokerAccess.Configure, maintain = BrokerAccess.Maintain;
                verify(1, configure, () => client.SetClockUtc(1700000000, 0));
                verify(2, read, () => client.GetSnapshot());
                verify(62, read, () => client.ReadPtm());
                verify(3, read, () => client.GetEstimatedClockTimeUtc());
                verify(4, configure, () => client.ConfigureUart(0, 115200));
                verify(5, configure, () => client.ReadUart(0, 32, 100));
                verify(6, configure, () => client.WriteUart(0, new byte[] { 1, 2, 3 }, 100));
                verify(7, configure, () => client.ControlHierarchy(1, false));
                verify(8, read, () => client.GetSmaConnector(1));
                verify(9, configure, () => client.SetSmaConnector(1, SmaDirection.Input, 0));
                verify(14, read, () => client.GetNmeaOutput());
                verify(15, configure, () => client.SetNmeaOutput(true, 115200, false));
                verify(16, read, () => client.GetIdentity());
                verify(17, read, () => client.GetSignalGenerator(1));
                verify(18, configure, () => client.SetSignalGenerator(1, false, 1000000000, 1000000, 0, false));
                verify(19, read, () => client.GetFrequencyCounter(1));
                verify(20, configure, () => client.SetFrequencyCounter(1, 1));
                verify(21, read, () => client.GetFlashStatus());
                verify(22, maintain, () => client.ReadFlash(0, 16));
                verify(23, maintain, () => client.EraseFlashSector(0, 4096));
                verify(24, maintain, () => client.ProgramFlashPage(0, new byte[] { 1, 2, 3 }));
                verify(25, read, () => client.ObserveUart(0, 100));
                verify(28, read, () => client.GetBoardLed(5));
                verify(31, read, () => client.GetMro50Status());
                verify(32, configure, () => client.SetMro50FineAdjustment(2400));
                verify(32, maintain, () => client.SaveMro50CoarseAdjustment());
                verify(33, read, () => client.GetCapabilities());
                verify(39, read, () => client.GetFpgaCapabilities());
                verify(40, read, () => client.GetClockTelemetry());
                verify(41, read, () => client.GetPpsEngine(1));
                verify(43, read, () => client.GetTimecodeEngine(1, 2));
                verify(45, read, () => client.GetTodParser());
                verify(47, read, () => client.GetFpgaImageInfo());
                verify(49, read, () => client.GetTimestampChannel(5));
                verify(51, configure, () => client.ReadTimestampEvents(0, 1));
                verify(52, read, () => client.GetClockAdjustment());
                verify(54, read, () => client.GetCoreInventory());
                verify(55, configure, () => client.ReadSignalCompletionEvents(1, 1));
                verify(56, read, () => client.GetFpgaImageContract());
                verify(58, read, () => client.GetNmeaUtc());
                verify(60, read, () => client.GetClockAdvanced());
            }
        }
        private static void Limited(string user, string password)
        {
            IntPtr token;
            if (!LogonUser(user, ".", password, 2, 0, out token)) throw new Win32Exception(Marshal.GetLastWin32Error());
            using (WindowsIdentity identity = new WindowsIdentity(token))
            using (WindowsImpersonationContext context = identity.Impersonate())
            {
                try
                {
                    using (BrokerConnection connection = new BrokerConnection())
                    {
                        Check(connection.Request(BrokerProtocol.Discover, null) != null, "standard user telemetry inventory");
                        Denied(() => connection.Request(BrokerProtocol.Oscillatord, BitConverter.GetBytes(3)), "standard user configure denied");
                        Denied(() => connection.Request(BrokerProtocol.Oscillatord, BitConverter.GetBytes(8)), "standard user maintenance denied");
                    }
                    // AU may exchange bytes but cannot create another server instance.
                    try { using (var spoof = BrokerNative.CreateServer(BrokerProtocol.PipeName, false)) { throw new Exception("standard user created pipe instance"); } }
                    catch (Win32Exception ex) { Check(ex.NativeErrorCode == 5, "standard user server creation denied"); }
                }
                finally { CloseHandle(token); }
            }
            Console.WriteLine("PASS: " + count + " standard user authorization checks");
        }
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
        [DllImport("kernel32.dll")]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool CloseHandle(IntPtr handle);
    }
}
