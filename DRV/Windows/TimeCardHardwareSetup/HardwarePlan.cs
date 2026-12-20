using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Management;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32;

namespace TimeCardHardwareSetup
{
    internal sealed class HardwarePlan
    {
        internal readonly string Board, Profile, Account, Cards;

        internal HardwarePlan(string board, string account, string cards)
        {
            Board = (board ?? "").Trim();
            Account = account ?? "";
            Cards = cards;
            if (string.Equals(Board, "Pro WS W890E-SAGE SE", StringComparison.OrdinalIgnoreCase))
                Profile = "W890";
            if (string.Equals(Board, "ROG MAXIMUS Z890 EXTREME", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "ProArt Z890-CREATOR WIFI", StringComparison.OrdinalIgnoreCase))
                Profile = "Z890";
            if (IsAsRock) Profile = "FE00Dual";
            if (string.Equals(Board, "Pro WS W790E-SAGE SE", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "ROG MAXIMUS Z790 EXTREME", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "ROG STRIX Z690-I GAMING WIFI", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "ROG STRIX Z790-G GAMING WIFI", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "ROG MAXIMUS Z690 EXTREME", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "Pro WS W790-ACE", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(Board, "ROG STRIX Z790-I GAMING WIFI", StringComparison.OrdinalIgnoreCase))
                Profile = "FE00Single";
        }

        private bool IsAsRock
        {
            get
            {
                return string.Equals(Board, "SP2C741D16-2T", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(Board, "W790D8UD-1L1N2T/BCM", StringComparison.OrdinalIgnoreCase);
            }
        }

        internal string DisplayName { get { return (IsAsRock ? "ASRock " : "ASUS ") + Board; } }

        internal static HardwarePlan Detect()
        {
            string board = Convert.ToString(Registry.GetValue(
                @"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\BIOS", "BaseBoardProduct", ""));
            return new HardwarePlan(board, DesktopAccount(), FindCards());
        }

        internal static string CardName(string id)
        {
            if (string.IsNullOrEmpty(id)) return null;
            string[] parts = id.ToUpperInvariant().Split('&');
            if (parts.Length < 2) return null;
            switch (parts[0] + "&" + parts[1])
            {
                case @"PCI\VEN_2163&DEV_1008": return "WiWi";
                case @"PCI\VEN_1AD7&DEV_A000": return "Orolia/Safran ART";
                case @"PCI\VEN_1D9B&DEV_0400": return "Meta";
                case @"PCI\VEN_18D4&DEV_1008": return "Celestica";
                default: return null;
            }
        }

        private static string FindCards()
        {
            try
            {
                var cards = new List<string>();
                using (var query = new ManagementObjectSearcher(
                    "SELECT PNPDeviceID FROM Win32_PnPEntity WHERE Present = TRUE AND PNPDeviceID LIKE 'PCI%'"))
                using (var devices = query.Get())
                {
                    foreach (ManagementObject device in devices)
                    using (device)
                    {
                        string name = CardName(device["PNPDeviceID"] as string);
                        if (name != null) cards.Add(name);
                    }
                }
                return cards.Count == 0 ? "None detected" : string.Join(", ", cards);
            }
            catch (ManagementException) { return "Detection unavailable"; }
            catch (COMException) { return "Detection unavailable"; }
            catch (UnauthorizedAccessException) { return "Detection unavailable"; }
        }

        [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool WTSQuerySessionInformation(IntPtr server, int session, int info, out IntPtr data, out int length);
        [DllImport("wtsapi32.dll")]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern void WTSFreeMemory(IntPtr data);

        private static string SessionValue(int session, int info)
        {
            IntPtr data;
            int length;
            if (!WTSQuerySessionInformation(IntPtr.Zero, session, info, out data, out length)) return "";
            try { return length > 2 ? Marshal.PtrToStringUni(data, length / 2 - 1) : ""; }
            finally { WTSFreeMemory(data); }
        }

        // Elevation may use another administrator's credentials. Never substitute
        // the elevated token, a different session or a service account.
        internal static string DesktopAccount()
        {
            int session;
            using (var process = Process.GetCurrentProcess()) session = process.SessionId;
            if (session == 0) return "";
            string name = SessionValue(session, 5); // WTSUserName
            string domain = SessionValue(session, 7); // WTSDomainName
            return string.IsNullOrWhiteSpace(name) || string.IsNullOrWhiteSpace(domain) ? "" : domain + "\\" + name;
        }

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool LookupAccountSid(string system, byte[] sid, StringBuilder user, ref int size,
            StringBuilder domain, ref int domainSize, out int use);

        internal static string ResolveUser(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) throw new InvalidOperationException("Enter the Windows account that uses Studio.");
            var sid = (SecurityIdentifier)new NTAccount(text.Trim()).Translate(typeof(SecurityIdentifier));
            if (!sid.IsAccountSid()) throw new InvalidOperationException("Choose a local or domain Windows user.");
            var bytes = new byte[sid.BinaryLength];
            sid.GetBinaryForm(bytes, 0);
            int use, n = 512, d = 512;
            if (!LookupAccountSid(null, bytes, new StringBuilder(n), ref n, new StringBuilder(d), ref d, out use))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (use != 1) throw new InvalidOperationException("Select an individual Windows user account.");
            return sid.Value;
        }
    }
}
