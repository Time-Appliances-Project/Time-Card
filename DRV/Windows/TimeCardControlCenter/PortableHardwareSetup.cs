using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace TimeCardControlCenter
{
    // Compiled only into the offline desktop bundle, never the Store app.
    internal static partial class PortableHardwareSetup
    {
        internal const string FileName = "TimeCardHardwareSetup-1.56.0-x64.exe";
#if !SIGNPATH_SETUP
        private const string QualifiedHash = "BA95CEA8A88BCE1409C09F6DB26CD4F1E5BEDFE0006E8E5CDF1C319E0D084870";
        private const int QualifiedLength = 1222656;
        private const string Publisher = "C2A048A48112DB11675154BCADEF66488F5B74C9";
#endif

        [StructLayout(LayoutKind.Sequential)]
        private struct FileInfo
        {
            public uint Size;
            public IntPtr Path, Handle, Subject;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct TrustData
        {
            public uint Size;
            public IntPtr Policy, Client;
            public uint UI, Revocation, Choice;
            public IntPtr File;
            public uint Action;
            public IntPtr State, Url;
            public uint Flags, Context;
            public IntPtr Signature;
        }
        [DllImport("wintrust.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int WinVerifyTrust(IntPtr parent, ref Guid action, ref TrustData data);

        private static void VerifyPublisher(string path, FileStream stream)
        {
            Guid action = new Guid("00AAC56B-CD44-11D0-8CC2-00C04FC295EE");
            var info = new FileInfo { Size = (uint)Marshal.SizeOf(typeof(FileInfo)), Handle = stream.SafeFileHandle.DangerousGetHandle() };
            // WTD_UI_NONE, WTD_CHOICE_FILE, WTD_STATEACTION_IGNORE.
            var data = new TrustData { Size = (uint)Marshal.SizeOf(typeof(TrustData)), UI = 2, Choice = 1 };
            try
            {
                info.Path = Marshal.StringToCoTaskMemUni(path);
                data.File = Marshal.AllocHGlobal((int)info.Size);
                Marshal.StructureToPtr(info, data.File, false);
                if (WinVerifyTrust(new IntPtr(-1), ref action, ref data) != 0)
                    throw new InvalidDataException("Windows could not verify the Hardware Setup signature.");
                using (var cert = new X509Certificate2(X509Certificate.CreateFromSignedFile(path)))
#if SIGNPATH_SETUP
                using (var sha = SHA256.Create())
                    if (BitConverter.ToString(sha.ComputeHash(cert.RawData)).Replace("-", "") != Publisher)
#else
                    if (cert.Thumbprint != Publisher)
#endif
                        throw new InvalidDataException("Hardware Setup has an unexpected publisher.");
            }
            finally
            {
                Marshal.FreeHGlobal(data.File);
                Marshal.FreeCoTaskMem(info.Path);
                GC.KeepAlive(stream);
            }
        }

        // Match the tested x64 build before and after Authenticode signing.
        // Only the PE checksum, certificate directory and appended signature vary.
        private static void VerifyBuild(FileStream file)
        {
            const string error = "Hardware Setup does not match this release. Extract the complete Studio ZIP again.";
            if (file.Length < QualifiedLength || file.Length > QualifiedLength + 1024 * 1024)
                throw new InvalidDataException(error);
            byte[] bytes = new byte[QualifiedLength];
            file.Position = 0;
            for (int offset = 0; offset < bytes.Length;)
            {
                int count = file.Read(bytes, offset, bytes.Length - offset);
                if (count == 0) throw new InvalidDataException(error);
                offset += count;
            }
            int pe = BitConverter.ToInt32(bytes, 60);
            if (pe < 64 || pe > bytes.Length - 176 || BitConverter.ToInt32(bytes, pe) != 0x4550 ||
                BitConverter.ToUInt16(bytes, pe + 24) != 0x20b) throw new InvalidDataException(error);
            int directory = pe + 24 + 144;
            if (BitConverter.ToUInt32(bytes, directory) != QualifiedLength ||
                BitConverter.ToUInt32(bytes, directory + 4) != file.Length - QualifiedLength)
                throw new InvalidDataException(error);
            Array.Clear(bytes, pe + 24 + 64, 4);
            Array.Clear(bytes, directory, 8);
            using (var sha = SHA256.Create())
                if (BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "") != QualifiedHash)
                    throw new InvalidDataException(error);
        }

        internal static int Install()
        {
            if (BrokerProtocol.IsPackaged)
                throw new InvalidOperationException("Use the separate hardware installer for packaged apps.");
            string path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, FileName);
            if (!File.Exists(path))
                throw new FileNotFoundException("Extract the entire Studio ZIP. Keep Hardware Setup beside Studio.");
            using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                VerifyBuild(file);
                file.Position = 0;
                VerifyPublisher(path, file);
                using (var process = Process.Start(new ProcessStartInfo(path, "/studio")
                    { UseShellExecute = true, WorkingDirectory = Environment.SystemDirectory }))
                {
                    if (process == null) throw new InvalidOperationException("Windows did not start Hardware Setup.");
                    process.WaitForExit();
                    return process.ExitCode;
                }
            }
        }
    }
}
