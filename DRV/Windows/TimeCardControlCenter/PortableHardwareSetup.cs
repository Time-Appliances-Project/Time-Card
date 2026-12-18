using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;

namespace TimeCardControlCenter
{
    // Compiled only into the offline desktop bundle, never the Store app.
    internal static class PortableHardwareSetup
    {
        private const string FileName = "TimeCardHardwareSetup-1.55.0-x64.exe";
        private const string ReleaseHash = "AAB6EE6BB828BA81888613EC9DCEAAAF78176C67F3C04848D6F897B3211C4CC3";

        internal static void Launch()
        {
            if (BrokerProtocol.IsPackaged)
                throw new InvalidOperationException("Use the separate hardware installer for packaged apps.");
            string path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, FileName);
            // Hold a read-only share until ShellExecute has opened the signed
            // release. The installer's own manifest requests Windows consent.
            using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (var sha = SHA256.Create())
            {
                if (BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "") != ReleaseHash)
                    throw new InvalidDataException("Hardware Setup does not match the signed 1.55 release. Extract the original bundle again.");
                using (Process.Start(new ProcessStartInfo(path)
                    { UseShellExecute = true, WorkingDirectory = Environment.SystemDirectory })) { }
            }
        }
    }
}
