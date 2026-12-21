using Microsoft.Win32.SafeHandles;
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace TimeCardControlCenter
{
    internal sealed class BrokerOperation
    {
        internal readonly int Id, InputSize, OutputSize;
        internal readonly string Name;
        internal readonly uint Code;
        internal readonly BrokerAccess Access;
        internal readonly bool Sized;
        internal BrokerOperation(int id, string name, uint access, int input,
            int output, BrokerAccess role, bool sized)
        {
            Id = id; Name = name; InputSize = input; OutputSize = output;
            Code = (0x22u << 16) | (access << 14) | ((0x800u + (uint)id) << 2);
            Access = role; Sized = sized;
        }

        internal BrokerAccess Validate(byte[] input)
        {
            input = input ?? new byte[0];
            if (InputSize >= 0 && input.Length != InputSize)
                throw new InvalidDataException("Invalid " + Name + " request length.");
            if (Sized && U32(input, 0) != input.Length)
                throw new InvalidDataException("Invalid " + Name + " structure size.");
            if (Id == 6 || Id == 24)
            {
                int length = checked((int)U32(input, Id == 6 ? 4 : 8));
                if (length < 1 || length > 256 || input.Length != 16 + length)
                    throw new InvalidDataException("Invalid transfer size.");
                if (Id == 24 && U32(input, 0) != input.Length)
                    throw new InvalidDataException("Invalid flash structure size.");
                if (Id == 6 && (U32(input, 0) > 3 || U32(input, 8) > 5000))
                    throw new InvalidDataException("Invalid UART request.");
            }
            if ((Id == 7 || Id == 48) && U32(input, 4) == 0)
            {
                ZeroTail(input, 8);
                return BrokerAccess.Read;
            }
            if (Id == 32 && U32(input, 4) == 3)
                return BrokerAccess.Maintain;
            if (Access == BrokerAccess.Read && InputSize > 0)
            {
                int selectorEnd = Id == 45 ? 4 : Id == 25 || Id == 43 ? 12 : 8;
                ZeroTail(input, selectorEnd);
                uint selector = U32(input, 4);
                if ((Id == 8 || Id == 17 || Id == 19) && (selector < 1 || selector > 4) ||
                    Id == 25 && (selector > 3 || U32(input, 8) > 5000) ||
                    Id == 28 && selector > 5 || Id == 41 && (selector < 1 || selector > 2) ||
                    Id == 43 && (selector < 1 || selector > 2 || U32(input, 8) < 1 || U32(input, 8) > 2) ||
                    Id == 49 && selector > 5)
                    throw new InvalidDataException("Invalid query selector.");
            }
            return Access;
        }

        private static void ZeroTail(byte[] input, int start)
        {
            for (int i = start; i < input.Length; i++)
                if (input[i] != 0) throw new InvalidDataException("Unexpected query fields.");
        }
        internal static uint U32(byte[] input, int offset)
        {
            if (input == null || offset < 0 || input.Length - offset < 4)
                throw new InvalidDataException("Truncated request.");
            return BitConverter.ToUInt32(input, offset);
        }
    }

    internal static class BrokerProtocol
    {
#if PACKAGED_BROKER
        internal const string ServiceName = "TimeCardStudioHardwareBroker";
        internal const string PipeName = "TimeCard.Studio.Hardware.v1";
#else
        internal const string ServiceName = "TimeCardHardwareBroker";
        internal const string PipeName = "TimeCard.Hardware.v1";
#endif
        internal const string PackageFamily = "AhmadByagowi.TimeCardControlCenter_s2byz2h66brw4";
        internal const int Magic = 0x31424354, Version = 1, MaximumPayload = 65536;
        internal const int Discover = 1001, Open = 1002, SetWindowsTime = 1003, Oscillatord = 1004;
        internal static readonly BrokerOperation[] Operations = {
            new BrokerOperation(1, "SetTime", 2, Marshal.SizeOf(typeof(TimeCardTimeRaw)), 0, BrokerAccess.Configure, false),
            new BrokerOperation(2, "GetInfo", 1, 0, Marshal.SizeOf(typeof(TimeCardInfoRaw)), BrokerAccess.Read, false),
            new BrokerOperation(3, "GetCrossTimestamp", 1, 0, Marshal.SizeOf(typeof(TimeCardCrossTimestampRaw)), BrokerAccess.Read, false),
            new BrokerOperation(4, "UartConfigure", 3, Marshal.SizeOf(typeof(TimeCardUartConfigRaw)), 0, BrokerAccess.Configure, false),
            new BrokerOperation(5, "UartRead", 3, Marshal.SizeOf(typeof(TimeCardUartReadRequestRaw)), 272, BrokerAccess.Configure, false),
            new BrokerOperation(6, "UartWrite", 3, -1, 8, BrokerAccess.Configure, false),
            new BrokerOperation(7, "Hierarchy", 3, Marshal.SizeOf(typeof(TimeCardHierarchyRaw)), Marshal.SizeOf(typeof(TimeCardHierarchyRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(8, "SmaQuery", 3, Marshal.SizeOf(typeof(TimeCardSmaControlRaw)), Marshal.SizeOf(typeof(TimeCardSmaControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(9, "SmaSet", 3, Marshal.SizeOf(typeof(TimeCardSmaControlRaw)), Marshal.SizeOf(typeof(TimeCardSmaControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(10, "I2cGetStatus", 1, 0, Marshal.SizeOf(typeof(TimeCardI2cStatusRaw)), BrokerAccess.Read, false),
            new BrokerOperation(11, "I2cProbe", 3, Marshal.SizeOf(typeof(TimeCardI2cProbeRaw)), Marshal.SizeOf(typeof(TimeCardI2cProbeRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(12, "I2cRead", 3, Marshal.SizeOf(typeof(TimeCardI2cReadRequestRaw)), 276, BrokerAccess.Configure, true),
            new BrokerOperation(13, "ClockSourceSet", 3, Marshal.SizeOf(typeof(TimeCardClockSourceRaw)), Marshal.SizeOf(typeof(TimeCardClockSourceRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(14, "NmeaQuery", 3, 0, Marshal.SizeOf(typeof(TimeCardNmeaControlRaw)), BrokerAccess.Read, false),
            new BrokerOperation(15, "NmeaSet", 3, Marshal.SizeOf(typeof(TimeCardNmeaControlRaw)), Marshal.SizeOf(typeof(TimeCardNmeaControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(16, "GetIdentity", 1, 0, Marshal.SizeOf(typeof(TimeCardIdentityRaw)), BrokerAccess.Read, false),
            new BrokerOperation(17, "SignalQuery", 3, Marshal.SizeOf(typeof(TimeCardSignalControlRaw)), Marshal.SizeOf(typeof(TimeCardSignalControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(18, "SignalSet", 3, Marshal.SizeOf(typeof(TimeCardSignalControlRaw)), Marshal.SizeOf(typeof(TimeCardSignalControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(19, "FrequencyQuery", 3, Marshal.SizeOf(typeof(TimeCardFrequencyControlRaw)), Marshal.SizeOf(typeof(TimeCardFrequencyControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(20, "FrequencySet", 3, Marshal.SizeOf(typeof(TimeCardFrequencyControlRaw)), Marshal.SizeOf(typeof(TimeCardFrequencyControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(21, "FlashQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardFlashStatusRaw)), BrokerAccess.Read, false),
            new BrokerOperation(22, "FlashRead", 3, Marshal.SizeOf(typeof(TimeCardFlashRangeRaw)), 272, BrokerAccess.Maintain, true),
            new BrokerOperation(23, "FlashErase", 3, Marshal.SizeOf(typeof(TimeCardFlashRangeRaw)), 16, BrokerAccess.Maintain, true),
            new BrokerOperation(24, "FlashProgram", 3, -1, 16, BrokerAccess.Maintain, false),
            new BrokerOperation(25, "UartObserve", 3, Marshal.SizeOf(typeof(TimeCardUartObserveRaw)), Marshal.SizeOf(typeof(TimeCardUartObserveRaw)), BrokerAccess.Read, true),
            new BrokerOperation(26, "I2cMuxQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardI2cMuxControlRaw)), BrokerAccess.Read, false),
            new BrokerOperation(27, "I2cMuxSet", 3, Marshal.SizeOf(typeof(TimeCardI2cMuxControlRaw)), Marshal.SizeOf(typeof(TimeCardI2cMuxControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(28, "LedQuery", 3, Marshal.SizeOf(typeof(TimeCardLedControlRaw)), Marshal.SizeOf(typeof(TimeCardLedControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(29, "LedSet", 3, Marshal.SizeOf(typeof(TimeCardLedControlRaw)), Marshal.SizeOf(typeof(TimeCardLedControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(30, "SensorQuery", 3, 0, Marshal.SizeOf(typeof(TimeCardSensorTelemetryRaw)), BrokerAccess.Read, false),
            new BrokerOperation(31, "Mro50Query", 1, 0, Marshal.SizeOf(typeof(TimeCardMro50StatusRaw)), BrokerAccess.Read, false),
            new BrokerOperation(32, "Mro50Control", 3, Marshal.SizeOf(typeof(TimeCardMro50ControlRaw)), Marshal.SizeOf(typeof(TimeCardMro50StatusRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(33, "GetCapabilities", 1, 0, Marshal.SizeOf(typeof(TimeCardCapabilitiesRaw)), BrokerAccess.Read, false),
            new BrokerOperation(34, "PhaseQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardPhaseSampleRaw)), BrokerAccess.Read, false),
            new BrokerOperation(35, "PhaseControl", 3, Marshal.SizeOf(typeof(TimeCardPhaseControlRaw)), Marshal.SizeOf(typeof(TimeCardPhaseControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(36, "PhcAdjust", 3, Marshal.SizeOf(typeof(TimeCardPhcAdjustRaw)), Marshal.SizeOf(typeof(TimeCardPhcAdjustRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(37, "DisciplineRead", 1, 0, Marshal.SizeOf(typeof(TimeCardDisciplineBlobRaw)), BrokerAccess.Read, false),
            new BrokerOperation(38, "DisciplineWrite", 3, Marshal.SizeOf(typeof(TimeCardDisciplineBlobRaw)), Marshal.SizeOf(typeof(TimeCardDisciplineBlobRaw)), BrokerAccess.Maintain, true),
            new BrokerOperation(39, "FpgaCapabilities", 1, 0, Marshal.SizeOf(typeof(TimeCardFpgaCapabilitiesRaw)), BrokerAccess.Read, false),
            new BrokerOperation(40, "ClockTelemetry", 1, 0, Marshal.SizeOf(typeof(TimeCardClockTelemetryRaw)), BrokerAccess.Read, false),
            new BrokerOperation(41, "PpsQuery", 3, Marshal.SizeOf(typeof(TimeCardPpsControlRaw)), Marshal.SizeOf(typeof(TimeCardPpsControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(42, "PpsSet", 3, Marshal.SizeOf(typeof(TimeCardPpsControlRaw)), Marshal.SizeOf(typeof(TimeCardPpsControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(43, "TimecodeQuery", 3, Marshal.SizeOf(typeof(TimeCardTimecodeControlRaw)), Marshal.SizeOf(typeof(TimeCardTimecodeControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(44, "TimecodeSet", 3, Marshal.SizeOf(typeof(TimeCardTimecodeControlRaw)), Marshal.SizeOf(typeof(TimeCardTimecodeControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(45, "TodQuery", 3, Marshal.SizeOf(typeof(TimeCardTodControlRaw)), Marshal.SizeOf(typeof(TimeCardTodControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(46, "TodSet", 3, Marshal.SizeOf(typeof(TimeCardTodControlRaw)), Marshal.SizeOf(typeof(TimeCardTodControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(47, "FpgaImageQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardFpgaImageInfoRaw)), BrokerAccess.Read, false),
            new BrokerOperation(48, "DisciplineLease", 3, Marshal.SizeOf(typeof(TimeCardDisciplineLeaseRaw)), Marshal.SizeOf(typeof(TimeCardDisciplineLeaseRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(49, "TimestampQuery", 3, Marshal.SizeOf(typeof(TimeCardTimestampControlRaw)), Marshal.SizeOf(typeof(TimeCardTimestampControlRaw)), BrokerAccess.Read, true),
            new BrokerOperation(50, "TimestampSet", 3, Marshal.SizeOf(typeof(TimeCardTimestampControlRaw)), Marshal.SizeOf(typeof(TimeCardTimestampControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(51, "TimestampRead", 3, Marshal.SizeOf(typeof(TimeCardTimestampBatchRaw)), Marshal.SizeOf(typeof(TimeCardTimestampBatchRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(52, "ClockAdjustQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardClockAdjustmentRaw)), BrokerAccess.Read, false),
            new BrokerOperation(53, "ClockAdjustSet", 3, Marshal.SizeOf(typeof(TimeCardClockAdjustmentRaw)), Marshal.SizeOf(typeof(TimeCardClockAdjustmentRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(54, "CoreInventoryQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardCoreInventoryRaw)), BrokerAccess.Read, false),
            new BrokerOperation(55, "SignalEventRead", 3, Marshal.SizeOf(typeof(TimeCardSignalEventBatchRaw)), Marshal.SizeOf(typeof(TimeCardSignalEventBatchRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(56, "FpgaContractQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardFpgaImageContractRaw)), BrokerAccess.Read, false),
            new BrokerOperation(57, "FpgaContractSet", 3, Marshal.SizeOf(typeof(TimeCardFpgaImageContractRaw)), Marshal.SizeOf(typeof(TimeCardFpgaImageContractRaw)), BrokerAccess.Maintain, true),
            new BrokerOperation(58, "NmeaUtcQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardNmeaUtcControlRaw)), BrokerAccess.Read, false),
            new BrokerOperation(59, "NmeaUtcSet", 3, Marshal.SizeOf(typeof(TimeCardNmeaUtcControlRaw)), Marshal.SizeOf(typeof(TimeCardNmeaUtcControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(60, "ClockAdvancedQuery", 1, 0, Marshal.SizeOf(typeof(TimeCardClockAdvancedControlRaw)), BrokerAccess.Read, false),
            new BrokerOperation(61, "ClockAdvancedSet", 3, Marshal.SizeOf(typeof(TimeCardClockAdvancedControlRaw)), Marshal.SizeOf(typeof(TimeCardClockAdvancedControlRaw)), BrokerAccess.Configure, true),
            new BrokerOperation(62, "GetPtm", 1, 0, Marshal.SizeOf(typeof(TimeCardPtmRaw)), BrokerAccess.Read, false),
        };

        internal static BrokerOperation Find(int id)
        {
            foreach (BrokerOperation operation in Operations)
                if (operation.Id == id) return operation;
            throw new InvalidDataException("Unsupported hardware operation.");
        }
        internal static BrokerOperation FindCode(uint code)
        {
            foreach (BrokerOperation operation in Operations)
                if (operation.Code == code) return operation;
            throw new InvalidDataException("Unsupported hardware command.");
        }
        internal static byte[] Header(int operation, int sequence, int length, int status)
        {
            if (length < 0 || length > MaximumPayload || sequence <= 0)
                throw new InvalidDataException("Invalid broker frame.");
            byte[] result = new byte[24];
            int[] fields = { Magic, Version, operation, sequence, length, status };
            for (int i = 0; i < fields.Length; i++)
                Buffer.BlockCopy(BitConverter.GetBytes(fields[i]), 0, result, i * 4, 4);
            return result;
        }
        internal static int[] DecodeHeader(byte[] header)
        {
            if (header == null || header.Length != 24)
                throw new InvalidDataException("Truncated broker header.");
            int[] fields = new int[6];
            for (int i = 0; i < fields.Length; i++) fields[i] = BitConverter.ToInt32(header, i * 4);
            if (fields[0] != Magic || fields[1] != Version || fields[3] <= 0 ||
                fields[4] < 0 || fields[4] > MaximumPayload)
                throw new InvalidDataException("Invalid broker protocol header.");
            return fields;
        }
        internal static async Task<byte[]> ReadAsync(Stream stream, int length,
            CancellationToken cancellation)
        {
            if (length < 0 || length > MaximumPayload)
                throw new InvalidDataException("Broker payload exceeds its limit.");
            byte[] bytes = new byte[length];
            for (int offset = 0; offset < length;)
            {
                int read = await stream.ReadAsync(bytes, offset, length - offset,
                    cancellation).ConfigureAwait(false);
                if (read == 0) throw new EndOfStreamException("Hardware broker disconnected.");
                offset += read;
            }
            return bytes;
        }
        internal static bool IsPackaged
        {
            get
            {
                uint length = 0;
                int result = GetCurrentPackageFamilyName(ref length, null);
                if (result == 15700) return false;
                if (result == 122) return true;
                throw new Win32Exception(result, "Windows package identity could not be established.");
            }
        }
        internal static bool IsAdministrator
        {
            get
            {
                using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                    return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
            }
        }
        internal static bool UseBroker
        {
            get
            {
#if TIMECARD_REMOTE_BRIDGE
                // OpenSSH uses a NETWORK logon token, which the local-only
                // broker intentionally denies. The console bridge may use the
                // driver's existing administrator ACL with its current token.
                // It does not elevate or change either ACL. Limited tokens
                // still require the broker, as before.
                return !IsAdministrator;
#else
                // The packaged UI always uses the authenticated local broker.
                return IsPackaged || !IsAdministrator;
#endif
            }
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int GetCurrentPackageFamilyName(ref uint length, StringBuilder family);
    }

    internal interface ITimeCardTransport : IDisposable
    {
        BrokerAccess Access { get; }
        byte[] Call(uint code, byte[] input, int outputSize);
        byte[] Request(int operation, byte[] input);
    }

    internal sealed class BrokerConnection : ITimeCardTransport
    {
        private NamedPipeClientStream pipe;
        private int sequence;
        private readonly object requestGate = new object();
        public BrokerAccess Access { get; private set; }
        internal BrokerConnection()
        {
            try { pipe = BrokerNative.ConnectVerified(BrokerProtocol.PipeName, BrokerProtocol.ServiceName); }
            catch (Win32Exception ex)
            {
                throw new Win32Exception(ex.NativeErrorCode,
                    "Time Card hardware service is unavailable. Install or repair Time Card Hardware Setup. " + ex.Message);
            }
        }
        internal void Open(string devicePath)
        {
            byte[] response = Request(BrokerProtocol.Open, Encoding.UTF8.GetBytes(devicePath));
            if (response.Length != 4) throw new InvalidDataException("Invalid broker access response.");
            Access = (BrokerAccess)BitConverter.ToInt32(response, 0);
        }
        internal static IList<string> DiscoverDevices()
        {
            using (BrokerConnection connection = new BrokerConnection())
            {
                string text = new UTF8Encoding(false, true).GetString(
                    connection.Request(BrokerProtocol.Discover, null));
                if (text.Length == 0) return new List<string>();
                string[] devices = text.Split('\n');
                if (devices.Length > 32) throw new InvalidDataException("Invalid broker inventory.");
                foreach (string device in devices)
                    if (device.Length > 1024 || !device.StartsWith(@"\\?\", StringComparison.Ordinal))
                        throw new InvalidDataException("Invalid broker device identity.");
                return devices;
            }
        }
        public byte[] Call(uint code, byte[] input, int outputSize)
        {
            BrokerOperation operation = BrokerProtocol.FindCode(code);
            if (operation.OutputSize != outputSize)
                throw new InvalidDataException("Unexpected broker output schema.");
            BrokerAccess required = operation.Validate(input);
            if ((Access & required) != required)
                throw new Win32Exception(5, "This account does not have the required hardware permission. Ask an administrator to update Time Card Hardware Setup.");
            byte[] response = Request(operation.Id, input);
            if (response.Length > outputSize)
                throw new InvalidDataException("Hardware broker response exceeded its schema.");
            return response;
        }
        public byte[] Request(int operation, byte[] input)
        {
            lock (requestGate) return RequestLocked(operation, input);
        }
        private byte[] RequestLocked(int operation, byte[] input)
        {
            if (pipe == null) throw new ObjectDisposedException("BrokerConnection");
            byte[] payload = input ?? new byte[0];
            if (sequence == int.MaxValue) throw new IOException("Broker session request limit reached.");
            int requestId = ++sequence;
            byte[] header = BrokerProtocol.Header(operation, requestId, payload.Length, 0);
            try
            {
                Run(pipe.WriteAsync(header, 0, header.Length));
                if (payload.Length > 0) Run(pipe.WriteAsync(payload, 0, payload.Length));
                int[] reply = BrokerProtocol.DecodeHeader(Read(24));
                if (reply[2] != operation || reply[3] != requestId)
                    throw new InvalidDataException("Mismatched broker response.");
                byte[] response = Read(reply[4]);
                if (reply[5] != 0)
                    throw new Win32Exception(reply[5], Encoding.UTF8.GetString(response));
                return response;
            }
            catch (Win32Exception) { throw; }
            catch { Dispose(); throw; }
        }
        private byte[] Read(int length)
        {
            Task<byte[]> task = BrokerProtocol.ReadAsync(pipe, length, CancellationToken.None);
            Run(task);
            return task.GetAwaiter().GetResult();
        }
        private void Run(Task task)
        {
            if (Task.WhenAny(task, Task.Delay(TimeSpan.FromSeconds(120))).GetAwaiter().GetResult() != task)
            {
                Dispose(); throw new TimeoutException("Time Card hardware service timed out.");
            }
            task.GetAwaiter().GetResult();
        }
        public void Dispose()
        {
            NamedPipeClientStream active = pipe; pipe = null;
            if (active != null) active.Dispose();
        }
    }

    internal static class BrokerNative
    {
#if PACKAGED_BROKER
        // SCM listens for this fixed ETW event. No caller data or commands are sent.
        [DllImport("advapi32.dll", ExactSpelling = true)]
        private static extern uint EventRegister(ref Guid id, IntPtr enable, IntPtr context, out long handle);
        [DllImport("advapi32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
        private static extern uint EventWriteString(long handle, byte level, long keyword, string data);
        [DllImport("advapi32.dll", ExactSpelling = true)]
        private static extern uint EventUnregister(long handle);
        private static void WakeBroker()
        {
            Guid id = new Guid("39b8d454-f6bb-4055-a81d-7cec369bd99c");
            long handle;
            uint error = EventRegister(ref id, IntPtr.Zero, IntPtr.Zero, out handle);
            if (error != 0) throw new Win32Exception((int)error);
            try
            {
                error = EventWriteString(handle, 4, 1, "Start");
                if (error != 0) throw new Win32Exception((int)error);
            }
            finally { EventUnregister(handle); }
        }
#endif
        internal static NamedPipeClientStream ConnectVerified(string pipeName, string serviceName)
        {
#if PACKAGED_BROKER
            if (serviceName == BrokerProtocol.ServiceName && pipeName == BrokerProtocol.PipeName)
            {
                // Retry startup only. Never resend a hardware operation.
                var elapsed = System.Diagnostics.Stopwatch.StartNew();
                long nextWake = 0;
                while (elapsed.ElapsedMilliseconds < 6000)
                {
                    try { return OpenVerified(pipeName, serviceName); }
                    catch (Win32Exception ex) when (ex.NativeErrorCode == 2 || ex.NativeErrorCode == 233 ||
                                                    ex.NativeErrorCode == 109 || ex.NativeErrorCode == 232 ||
                                                    ex.NativeErrorCode == 1062)
                    {
                        if (elapsed.ElapsedMilliseconds >= nextWake)
                        {
                            WakeBroker();
                            nextWake = elapsed.ElapsedMilliseconds + 1000;
                        }
                        Thread.Sleep(75);
                    }
                }
            }
#endif
            return OpenVerified(pipeName, serviceName);
        }
        private static NamedPipeClientStream OpenVerified(string pipeName, string serviceName)
        {
            if (pipeName.IndexOfAny(new[] { '\\', '/', ':' }) >= 0)
                throw new ArgumentException("Invalid local pipe name.");
            string path = @"\\.\pipe\" + pipeName;
            SafePipeHandle handle = null;
            for (int attempt = 0; attempt < 3; attempt++)
            {
                handle = CreateFile(path, 0x00100003, 0, IntPtr.Zero, 3,
                    0x40000000 | 0x00100000 | 0x00010000, IntPtr.Zero);
                if (!handle.IsInvalid) break;
                int error = Marshal.GetLastWin32Error(); handle.Dispose();
                if (error != 231 || attempt == 2) throw new Win32Exception(error);
                if (!WaitNamedPipe(path, 3000)) throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            try
            {
                uint process;
                if (!GetNamedPipeServerProcessId(handle, out process))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                IntPtr manager = OpenSCManager(null, null, 1);
                if (manager == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
                try
                {
                    IntPtr service = OpenService(manager, serviceName, 4);
                    if (service == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
                    try
                    {
                        ServiceProcessStatus status;
                        uint needed;
                        if (!QueryServiceStatusEx(service, 0, out status,
                            (uint)Marshal.SizeOf(typeof(ServiceProcessStatus)), out needed))
                            throw new Win32Exception(Marshal.GetLastWin32Error());
#if PACKAGED_BROKER
                        if (status.ProcessId == process && (status.State == 2 || status.State == 3))
                            throw new Win32Exception(1062);
#endif
                        if (status.State != 4 || status.ProcessId != process)
                            throw new UnauthorizedAccessException("The named-pipe server is not the registered hardware service.");
                    }
                    finally { CloseServiceHandle(service); }
                }
                finally { CloseServiceHandle(manager); }
                return new NamedPipeClientStream(PipeDirection.InOut, true, true, handle);
            }
            catch { handle.Dispose(); throw; }
        }

        internal static NamedPipeServerStream CreateServer(string pipeName, bool first)
        {
            IntPtr descriptor;
            uint descriptorSize;
            // AU can exchange bytes but cannot create another server instance.
            string sddl = "D:P(D;;GA;;;AN)(D;;GA;;;NU)(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x00120183;;;AU)";
            if (!ConvertStringSecurityDescriptorToSecurityDescriptor(sddl, 1,
                out descriptor, out descriptorSize)) throw new Win32Exception(Marshal.GetLastWin32Error());
            try
            {
                SecurityAttributes attributes = new SecurityAttributes
                { Length = Marshal.SizeOf(typeof(SecurityAttributes)), Descriptor = descriptor };
                SafePipeHandle handle = CreateNamedPipe(@"\\.\pipe\" + pipeName,
                    3u | 0x40000000u | (first ? 0x00080000u : 0u), 8u, 32,
                    65536, 65536, 0, ref attributes);
                if (handle.IsInvalid)
                {
                    int error = Marshal.GetLastWin32Error(); handle.Dispose(); throw new Win32Exception(error);
                }
                try { return new NamedPipeServerStream(PipeDirection.InOut, true, false, handle); }
                catch { handle.Dispose(); throw; }
            }
            finally { LocalFree(descriptor); }
        }
        internal static string ClientPackage(NamedPipeServerStream pipe)
        {
            uint process;
            if (!GetNamedPipeClientProcessId(pipe.SafePipeHandle, out process))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            IntPtr handle = OpenProcess(0x1000, false, process);
            if (handle == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            try
            {
                uint size = 0;
                int result = GetPackageFamilyName(handle, ref size, null);
                if (result == 15700) return string.Empty;
                if (result != 122) throw new Win32Exception(result);
                StringBuilder family = new StringBuilder(checked((int)size));
                result = GetPackageFamilyName(handle, ref size, family);
                if (result != 0) throw new Win32Exception(result);
                if (!string.Equals(family.ToString(), BrokerProtocol.PackageFamily, StringComparison.Ordinal))
                    return string.Empty;
                // Package context alone is insufficient: debugging tools can inherit it.
                // Require the installed UI executable in a staged, non-development package.
                size = 0;
                result = GetPackageFullName(handle, ref size, null);
                if (result != 122) throw new Win32Exception(result);
                StringBuilder fullName = new StringBuilder(checked((int)size));
                result = GetPackageFullName(handle, ref size, fullName);
                if (result != 0) throw new Win32Exception(result);
                // Resolve machine staging, independent of the service account's package registrations.
                size = 0;
                result = GetStagedPackagePathByFullName(fullName.ToString(), ref size, null);
                if (result != 122) return string.Empty;
                StringBuilder root = new StringBuilder(checked((int)size));
                result = GetStagedPackagePathByFullName(fullName.ToString(), ref size, root);
                if (result != 0) return string.Empty;
                int origin;
                if (GetStagedPackageOrigin(fullName.ToString(), out origin) != 0 ||
                    (origin != 3 && origin != 5 && origin != 6)) return string.Empty;
                string owner = Directory.GetAccessControl(root.ToString()).GetOwner(typeof(SecurityIdentifier)).Value;
                if (owner != "S-1-5-18" && owner !=
                    "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464") return string.Empty;
                uint length = 32768;
                StringBuilder image = new StringBuilder(checked((int)length));
                if (!QueryFullProcessImageName(handle, 0, image, ref length))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                return IsInstalledAppImage(root.ToString(), image.ToString()) ? family.ToString() : string.Empty;
            }
            finally { CloseHandle(handle); }
        }
        internal static bool IsInstalledAppImage(string packageRoot, string image)
        {
            return !string.IsNullOrEmpty(packageRoot) && !string.IsNullOrEmpty(image) &&
                string.Equals(Path.Combine(packageRoot, "TimeCardControlCenter.exe"), image, StringComparison.OrdinalIgnoreCase);
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int GetPackageFullName(IntPtr process, ref uint length, StringBuilder name);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int GetStagedPackagePathByFullName(string name, ref uint length, StringBuilder path);
        [DllImport("kernelbase.dll", CharSet = CharSet.Unicode)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int GetStagedPackageOrigin(string name, out int origin);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder image, ref uint length);
        [StructLayout(LayoutKind.Sequential)]
        private struct SecurityAttributes { internal int Length; internal IntPtr Descriptor; internal int Inherit; }
        [StructLayout(LayoutKind.Sequential)]
        private struct ServiceProcessStatus
        { internal uint Type, State, Accepted, Win32Exit, ServiceExit, Checkpoint, Hint, ProcessId, Flags; }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern SafePipeHandle CreateFile(string name, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool WaitNamedPipe(string name, uint timeout);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern SafePipeHandle CreateNamedPipe(string name, uint mode, uint pipeMode, uint max, uint output, uint input, uint timeout, ref SecurityAttributes attributes);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool ConvertStringSecurityDescriptorToSecurityDescriptor(string sddl, uint revision, out IntPtr descriptor, out uint size);
        [DllImport("kernel32.dll")]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern IntPtr LocalFree(IntPtr pointer);
        [DllImport("kernel32.dll", SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint process);
        [DllImport("kernel32.dll", SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe, out uint process);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern IntPtr OpenSCManager(string machine, string database, uint access);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern IntPtr OpenService(IntPtr manager, string name, uint access);
        [DllImport("advapi32.dll", SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool QueryServiceStatusEx(IntPtr service, int level, out ServiceProcessStatus status, uint size, out uint needed);
        [DllImport("advapi32.dll")]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool CloseServiceHandle(IntPtr handle);
        [DllImport("kernel32.dll", SetLastError = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern IntPtr OpenProcess(uint access, bool inherit, uint process);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int GetPackageFamilyName(IntPtr process, ref uint length, StringBuilder family);
        [DllImport("kernel32.dll")]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern bool CloseHandle(IntPtr handle);
    }
}
