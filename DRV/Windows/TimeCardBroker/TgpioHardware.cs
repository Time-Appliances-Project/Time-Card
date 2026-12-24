// Copyright (c) 2026 Ahmad Byagowi.
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;
using System;
using System.ComponentModel;
using System.IO;
using System.Diagnostics.Eventing.Reader;
using System.Globalization;
using System.Xml;
using System.Management;
using System.Runtime.InteropServices;

namespace TimeCardControlCenter
{
    // Only this service assembly opens the fixed TGPIO device. No address,
    // device path, or arbitrary IOCTL is accepted from a pipe client.
    internal sealed class TgpioHardware : ITgpioHardware, ITgpioLowStop
    {
        private readonly SafeFileHandle handle;
        public TgpioInformation Information { get; private set; }
        internal TgpioHardware()
        {
            string board = ReadBoard();
            ulong expectedAddress = TgpioBoardProfile.FirstAddress(board);
            if (expectedAddress == 0) throw new Win32Exception(50, "TGPIO is not qualified for this motherboard: " + board);
            handle = CreateFile(@"\\.\TGPIO", 0xc0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (handle.IsInvalid)
            {
                int error = Marshal.GetLastWin32Error(); handle.Dispose();
                throw new Win32Exception(error, "TGPIO is unavailable. Install the signed driver for this motherboard using Hardware Setup.");
            }
            try
            {
                byte[] info = Io(0, null, 48);
                Information = new TgpioInformation {
                    ArtFrequencyHz = TgpioProtocol.U64(info, 0), TscNumerator = TgpioProtocol.U32(info, 8),
                    TscDenominator = TgpioProtocol.U32(info, 12), TscAdjust = TgpioProtocol.U64(info, 16),
                    BlockCount = TgpioProtocol.U32(info, 24),
                    Addresses = new[] { TgpioProtocol.U64(info, 32), TgpioProtocol.U64(info, 40) },
                    Features = TgpioFeatures.Capture | TgpioFeatures.PeriodicOutput | TgpioFeatures.CrossTimestamp | TgpioFeatures.InvertOutput,
                    DriverVersion = DriverVersion(), HypervisorPresent = HypervisorPresent()
                };
                if (Information.BlockCount < 1 || Information.BlockCount > 2 || Information.ArtFrequencyHz == 0 ||
                    Information.TscNumerator == 0 || Information.TscDenominator == 0)
                    throw new InvalidDataException("The TGPIO driver returned invalid hardware information.");
                if (!TgpioBoardProfile.Matches(board, Information.BlockCount, Information.Addresses[0], Information.Addresses[1]))
                    throw new Win32Exception(50, "The installed TGPIO board profile does not match this motherboard. Repair the driver using Hardware Setup.");
                try
                {
                    byte[] capabilities = Io(8, null, 32);
                    if (TgpioProtocol.U32(capabilities, 0) != 1 || TgpioProtocol.U32(capabilities, 4) != 32)
                        throw new InvalidDataException("Unsupported TGPIO driver capabilities.");
                    Information.Features = (TgpioFeatures)TgpioProtocol.U32(capabilities, 8);
                }
                catch (Win32Exception ex) { if (ex.NativeErrorCode != 1 && ex.NativeErrorCode != 50 && ex.NativeErrorCode != 87) throw; }
            }
            catch { handle.Dispose(); throw; }
        }
        private static string ReadBoard()
        {
            using (var query = new ManagementObjectSearcher("SELECT Product FROM Win32_BaseBoard"))
            {
                query.Options.Timeout = TimeSpan.FromSeconds(5);
                using (ManagementObjectCollection rows = query.Get())
                    foreach (ManagementObject row in rows)
                        using (row)
                        {
                            string board = Convert.ToString(row["Product"], System.Globalization.CultureInfo.InvariantCulture).Trim();
                            if (board.Length > 128) board = board.Substring(0, 128);
                            return board;
                        }
            }
            return "Unknown motherboard";
        }
        internal static TgpioAvailability Probe()
        {
            var result = new TgpioAvailability { Board = "Unknown motherboard" };
            try
            {
                result.Board = ReadBoard(); result.Supported = TgpioBoardProfile.FirstAddress(result.Board) != 0;
                if (!result.Supported)
                {
                    result.Reason = "No TGPIO profile for " + result.Board + ". Supported boards include " +
                        TgpioBoardProfile.Models + ".";
                    return result;
                }
                using (var hardware = new TgpioHardware())
                {
                    result.Ready = true;
                    result.Reason = result.Board + ": TGPIO-TSync " + hardware.Information.DriverVersion + ". " +
                        (hardware.Information.HypervisorPresent ? "Hypervisor active. Verify output timing with an external reference." : "Hardware timing is available.");
                }
            }
            catch (Exception ex) { result.Reason = "TGPIO is unavailable. " + ex.Message; }
            return result;
        }
        private static bool HypervisorPresent()
        {
            // Fail closed when the platform timing condition cannot be verified.
            using (var query = new ManagementObjectSearcher("SELECT HypervisorPresent FROM Win32_ComputerSystem"))
            {
                query.Options.Timeout = TimeSpan.FromSeconds(5);
                using (ManagementObjectCollection rows = query.Get())
                    foreach (ManagementObject row in rows)
                        using (row)
                        {
                            object state = row["HypervisorPresent"];
                            if (!(state is bool)) throw new InvalidOperationException("Cannot verify the Windows hypervisor state.");
                            return (bool)state;
                        }
            }
            throw new InvalidOperationException("Cannot verify the Windows hypervisor state.");
        }
        private static string DriverVersion()
        {
            using (RegistryKey enumeration = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\tgpio\Enum"))
            {
                string instance = enumeration == null ? null : enumeration.GetValue("0") as string;
                if (string.IsNullOrEmpty(instance)) return "Unknown";
                using (RegistryKey device = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Enum\" + instance))
                {
                    string driver = device == null ? null : device.GetValue("Driver") as string;
                    if (string.IsNullOrEmpty(driver)) return "Unknown";
                    using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Class\" + driver))
                        return key == null ? "Unknown" : Convert.ToString(key.GetValue("DriverVersion"), System.Globalization.CultureInfo.InvariantCulture);
                }
            }
        }
        private byte[] Io(int index, byte[] input, int outputSize)
        {
            byte[] output = new byte[outputSize]; uint returned;
            if (!DeviceIoControl(handle, 0x222000u + checked((uint)index * 4), input, input == null ? 0 : input.Length,
                output, output.Length, out returned, IntPtr.Zero)) throw new Win32Exception(Marshal.GetLastWin32Error());
            if (returned != outputSize) throw new InvalidDataException("Unexpected TGPIO driver response length.");
            return output;
        }
        public ulong ArtNow() { return TgpioProtocol.U64(Io(1, null, 32), 24); }
        public TgpioSnapshot Snapshot()
        {
            byte[] cross = Io(1, null, 32);
            var result = new TgpioSnapshot {
                ObservedUtc = DateTime.UtcNow, Blocks = new TgpioBlockStatus[2], Captures = new TgpioCapture[2],
                CrossTimestamp = new TgpioCrossTimestamp { TscBefore = TgpioProtocol.U64(cross, 0), TscAfter = TgpioProtocol.U64(cross, 8),
                    SystemFileTime = TgpioProtocol.U64(cross, 16), ArtCycles = TgpioProtocol.U64(cross, 24) }
            };
            for (uint i = 0; i < 2; i++)
            {
                var state = new TgpioBlockStatus { Block = i }; result.Blocks[i] = state;
                if (i >= Information.BlockCount) continue;
                byte[] status = Io(7, TgpioProtocol.Words(i), 40);
                state.Direction = (TgpioDirection)TgpioProtocol.U32(status, 0); state.Control = TgpioProtocol.U32(status, 4);
                state.Compare = TgpioProtocol.U64(status, 8); state.Interval = TgpioProtocol.U64(status, 16);
                state.EventCount = TgpioProtocol.U64(status, 24); state.TrackedHigh = TgpioProtocol.U32(status, 32) != 0;
                if (state.Direction == TgpioDirection.Input)
                {
                    byte[] capture = Io(3, TgpioProtocol.Words(i), 32);
                    result.Captures[i] = new TgpioCapture { Block = i, EventCount = TgpioProtocol.U64(capture, 0),
                        ArtCycles = TgpioProtocol.U64(capture, 8), TscNow = TgpioProtocol.U64(capture, 16), SystemFileTime = TgpioProtocol.U64(capture, 24) };
                }
            }
            return result;
        }
        // Optional W890 optimization. The event only schedules an initial
        // deadline. It can never validate or change the clock itself.
        internal static byte[] ResumeHint(string xml, uint generation, DateTime entryUtc)
        {
            var doc = new XmlDocument { XmlResolver = null };
            using (var reader = XmlReader.Create(new StringReader(xml), new XmlReaderSettings {
                DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 65536 }))
                doc.Load(reader);
            var fields = new System.Collections.Generic.Dictionary<string, string>();
            foreach (XmlElement item in doc.GetElementsByTagName("Data"))
            {
                string name = item.GetAttribute("Name");
                if (fields.ContainsKey(name)) return null;
                fields.Add(name, item.InnerText);
            }
            string state, stamp, bios, wake, read;
            DateTime utc;
            uint biosMs, wakeMs, readMs;
            if (!fields.TryGetValue("EffectiveState", out state) || state != "5" ||
                !fields.TryGetValue("WakeTime", out stamp) ||
                !DateTime.TryParse(stamp, CultureInfo.InvariantCulture,
                    DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out utc) ||
                Math.Abs((utc - entryUtc).TotalSeconds) > 3 ||
                !fields.TryGetValue("BiosInitDuration", out bios) ||
                !fields.TryGetValue("WakeDuration", out wake) ||
                !fields.TryGetValue("HiberReadDuration", out read) ||
                !uint.TryParse(bios, out biosMs) || !uint.TryParse(wake, out wakeMs) ||
                !uint.TryParse(read, out readMs)) return null;
            return TgpioProtocol.Words(generation, biosMs, wakeMs, readMs);
        }

        public bool TryStopLow(uint block)
        {
            if (Information.BlockCount != 2 || block >= 2 ||
                Information.Addresses[0] != 0xf6801210UL || Information.Addresses[1] != 0xf6801310UL)
                return false;
            uint returned;
            return DeviceIoControl(handle, 0x22a044u, TgpioProtocol.Words(block), 4, null, 0,
                out returned, IntPtr.Zero);
        }

        private void TryResumeHint()
        {
            if (Information.ArtFrequencyHz != 25000000 || Information.TscNumerator != 216 ||
                Information.TscDenominator != 2 || Information.BlockCount != 2 ||
                Information.Addresses[0] != 0xf6801210UL || Information.Addresses[1] != 0xf6801310UL) return;
            try
            {
                byte[] clock = Io(12, null, 40);
                if (TgpioProtocol.U32(clock, 4) != 5) return; // provisional D0 clock only
                byte[] cross = Io(1, null, 32);
                ulong cycles = TgpioProtocol.U64(cross, 24);
                if (cycles > 25000000UL * 86400 * 30) return;
                var entry = DateTime.FromFileTimeUtc(checked((long)TgpioProtocol.U64(cross, 16)))
                    .AddTicks(-(long)(cycles * 2 / 5));
                var query = new EventLogQuery("System", PathType.LogName,
                    "*[System[Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1]]")
                    { ReverseDirection = true };
                using (var reader = new EventLogReader(query))
                using (var record = reader.ReadEvent(TimeSpan.FromMilliseconds(100)))
                {
                    if (record == null) return;
                    byte[] data = ResumeHint(record.ToXml(), TgpioProtocol.U32(clock, 0), entry);
                    uint returned;
                    // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x810, METHOD_BUFFERED, FILE_WRITE_ACCESS).
                    if (data != null)
                        DeviceIoControl(handle, 0x22a040u, data, data.Length, null, 0, out returned, IntPtr.Zero);
                }
            }
            catch (Exception ex) when (ex is Win32Exception || ex is EventLogException ||
                ex is UnauthorizedAccessException || ex is System.Security.SecurityException ||
                ex is XmlException || ex is InvalidDataException || ex is ArgumentException ||
                ex is OverflowException || ex is TimeoutException)
            {
                // Missing telemetry and older drivers retain the ordinary output path.
            }
        }

        public void Execute(int operation, byte[] input)
        {
            TgpioProtocol.Validate(operation, input);
            if (operation == TgpioProtocol.Input) Io(2, input, 0);
            else if (operation == TgpioProtocol.Stop) Io(5, input, 0);
            else if (operation == TgpioProtocol.Invert) Io(6, input, 0);
            else if (operation == TgpioProtocol.Output)
            {
                RequireFeature(TgpioFeatures.PeriodicOutput);
                ulong high = TgpioProtocol.U64(input, 8), low = TgpioProtocol.U64(input, 16);
                if (low != 0 && high != low) RequireFeature(TgpioFeatures.AsymmetricDuty);
                TryResumeHint();
                Io(4, input, 0);
            }
            else if (operation == TgpioProtocol.Pulse) { RequireFeature(TgpioFeatures.OneShot); Io(9, input, 0); }
            else if (operation == TgpioProtocol.Phase) { RequireFeature(TgpioFeatures.PhaseAdjustment); Io(10, input, 0); }
            else if (operation == TgpioProtocol.Watchdog) { RequireFeature(TgpioFeatures.OutputWatchdog); Io(11, input, 0); }
            else throw new InvalidDataException("Unsupported native TGPIO operation.");
        }
        private void RequireFeature(TgpioFeatures feature)
        {
            if ((Information.Features & feature) == 0)
                throw new Win32Exception(50, "This TGPIO driver does not implement that timing operation. Install the qualified driver update.");
        }
        public void Dispose() { handle.Dispose(); }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool DeviceIoControl(SafeFileHandle file, uint code, byte[] input, int inputLength,
            byte[] output, int outputLength, out uint returned, IntPtr overlapped);
    }
}
