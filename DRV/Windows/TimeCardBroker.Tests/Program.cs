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
    internal static class Tests
    {
        private static int count;
        private static void Check(bool value, string name)
        { if (!value) throw new Exception("FAIL: " + name); count++; }
        private static void Reject(Action action, string name)
        { try { action(); } catch (InvalidDataException) { count++; return; } throw new Exception("Accepted: " + name); }
        private static void Denied(Action action, string name)
        { try { action(); } catch (Win32Exception ex) { Check(ex.NativeErrorCode == 5, name); return; } throw new Exception("Authorized: " + name); }
        private static void Main(string[] args)
        {
            if (args.Length == 2) { Limited(args[0], args[1]); return; }
            Check(BrokerProtocol.Operations.Length == 61, "all ABI operations classified");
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
            string sid = WindowsIdentity.GetCurrent().User.Value;
            const string policy = @"SOFTWARE\TimeCard\HardwareBroker";
            try
            {
                Check(BrokerServer.EvaluateAccess(false, BrokerProtocol.PackageFamily, sid) == BrokerAccess.Read, "missing grant is read only");
                using (RegistryKey key = Registry.LocalMachine.CreateSubKey(policy + @"\Operators")) key.SetValue(sid, 1, RegistryValueKind.DWord);
                Check(BrokerServer.EvaluateAccess(false, "Unrelated.Package", sid) == BrokerAccess.Read, "wrong package cannot use grant");
                Check(BrokerServer.EvaluateAccess(false, BrokerProtocol.PackageFamily, sid) == (BrokerAccess.Read | BrokerAccess.Configure), "authorized Store operator");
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
