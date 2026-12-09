// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.IO;
using System.Text;

namespace TimeCardControlCenter
{
    internal static class TgpioProtocol
    {
        internal const int Open = 1100, Snapshot = 1101, Input = 1102,
            Output = 1103, Stop = 1104, Invert = 1105, Inputs = 1106,
            Pulse = 1107, Phase = 1108, Watchdog = 1109, StopAll = 1110, Close = 1111, Availability = 1112;
        internal static bool IsOperation(int op) { return op >= Open && op <= Availability; }
        internal static BrokerAccess Validate(int op, byte[] data)
        {
            if (data == null) data = new byte[0];
            int length = op == Open || op == Snapshot || op == StopAll || op == Availability ? 0 :
                op == Input || op == Phase || op == Watchdog ? 16 :
                op == Output || op == Pulse ? 32 : op == Inputs ? 8 : 4;
            if (!IsOperation(op) || data.Length != length) throw new InvalidDataException("Invalid TGPIO request schema.");
            if (op == Open || op == Snapshot || op == Availability) return BrokerAccess.Read;
            if (op == Close)
            {
                if (U32(data, 0) > 3) throw new InvalidDataException("Invalid retained-output mask.");
                return U32(data, 0) == 0 ? BrokerAccess.Read : BrokerAccess.Configure;
            }
            if (op != Inputs && op != StopAll && U32(data, 0) > 1)
                throw new InvalidDataException("TGPIO block must be 0 or 1.");
            if (op == Input && (U32(data, 4) > 1 || U32(data, 8) > 2 || U32(data, 12) != 0))
                throw new InvalidDataException("Invalid TGPIO input configuration.");
            if (op == Inputs && (U32(data, 0) > 2 || U32(data, 4) > 2))
                throw new InvalidDataException("Invalid TGPIO input edges.");
            if (op == Output || op == Pulse)
            {
                if (U32(data, 4) != 0 || U64(data, 8) == 0 || U64(data, 8) > ulong.MaxValue / 4 ||
                    op == Output && U64(data, 16) > ulong.MaxValue / 4 || op == Pulse && U64(data, 24) != 0)
                    throw new InvalidDataException("Invalid TGPIO output parameters.");
            }
            if (op == Phase && U32(data, 4) != 0)
                throw new InvalidDataException("Reserved TGPIO phase field must be zero.");
            if (op == Watchdog && (U32(data, 8) != 0 || U32(data, 12) != 0 || U32(data, 4) > 3600000))
                throw new InvalidDataException("Invalid TGPIO watchdog configuration.");
            return BrokerAccess.Configure;
        }
        internal static void CheckFeatures(int operation, byte[] input, TgpioInformation information)
        {
            TgpioFeatures required = operation == Input || operation == Inputs ? TgpioFeatures.Capture :
                operation == Output ? TgpioFeatures.PeriodicOutput : operation == Pulse ? TgpioFeatures.OneShot :
                operation == Phase ? TgpioFeatures.PhaseAdjustment : operation == Invert ? TgpioFeatures.InvertOutput :
                operation == Watchdog ? TgpioFeatures.OutputWatchdog : 0;
            if (operation == Output && U64(input, 16) != 0 && U64(input, 8) != U64(input, 16)) required |= TgpioFeatures.AsymmetricDuty;
            if ((information.Features & required) != required)
                throw new System.ComponentModel.Win32Exception(50, "The installed TGPIO driver does not support this operation.");
            if (information.HypervisorPresent && (operation == Output || operation == Pulse || operation == Phase))
                throw new System.ComponentModel.Win32Exception(50, "Precision output timing requires a qualified Windows boot without the hypervisor.");
        }
        internal static uint U32(byte[] data, int offset) { return BitConverter.ToUInt32(data, offset); }
        internal static ulong U64(byte[] data, int offset) { return BitConverter.ToUInt64(data, offset); }
        internal static byte[] Words(params uint[] words)
        {
            var data = new byte[words.Length * 4];
            for (int i = 0; i < words.Length; i++) Buffer.BlockCopy(BitConverter.GetBytes(words[i]), 0, data, i * 4, 4);
            return data;
        }
        internal static byte[] EncodeAvailability(TgpioAvailability availability)
        {
            using (var data = new MemoryStream()) using (var writer = new BinaryWriter(data, Encoding.UTF8))
            {
                writer.Write(1u); writer.Write((availability.Supported ? 1u : 0u) | (availability.Ready ? 2u : 0u));
                foreach (string value in new[] { availability.Board, availability.Reason })
                {
                    byte[] bytes = Encoding.UTF8.GetBytes(value ?? string.Empty);
                    if (bytes.Length > 1024) throw new InvalidDataException("TGPIO availability text is too long.");
                    writer.Write(bytes.Length); writer.Write(bytes);
                }
                return data.ToArray();
            }
        }
        internal static TgpioAvailability DecodeAvailability(byte[] data)
        {
            if (data == null || data.Length < 16 || data.Length > 2064) throw new InvalidDataException("Invalid TGPIO availability response.");
            using (var reader = new BinaryReader(new MemoryStream(data)))
            {
                if (reader.ReadUInt32() != 1) throw new InvalidDataException("Unsupported TGPIO availability schema.");
                uint flags = reader.ReadUInt32();
                if (flags > 3 || flags == 2) throw new InvalidDataException("Invalid TGPIO platform flags.");
                var values = new string[2];
                for (int i = 0; i < values.Length; i++)
                {
                    int count = reader.ReadInt32();
                    if (count < 0 || count > 1024 || count > reader.BaseStream.Length - reader.BaseStream.Position)
                        throw new InvalidDataException("Invalid TGPIO platform text length.");
                    values[i] = new UTF8Encoding(false, true).GetString(reader.ReadBytes(count));
                }
                if (reader.BaseStream.Position != data.Length) throw new InvalidDataException("Unexpected TGPIO platform fields.");
                return new TgpioAvailability { Supported = (flags & 1) != 0, Ready = (flags & 2) != 0, Board = values[0], Reason = values[1] };
            }
        }
        internal static byte[] EncodeInformation(TgpioInformation info, BrokerAccess access)
        {
            using (var buffer = new MemoryStream())
            using (var w = new BinaryWriter(buffer, Encoding.UTF8))
            {
                w.Write(1u); w.Write((uint)access); w.Write((uint)info.Features); w.Write(info.HypervisorPresent ? 1u : 0u);
                w.Write(info.ArtFrequencyHz); w.Write(info.TscNumerator); w.Write(info.TscDenominator);
                w.Write(info.TscAdjust); w.Write(info.BlockCount); w.Write(0u);
                w.Write(info.Addresses[0]); w.Write(info.Addresses[1]);
                byte[] version = Encoding.UTF8.GetBytes(info.DriverVersion ?? string.Empty);
                if (version.Length > 128) throw new InvalidDataException("Invalid TGPIO driver version.");
                w.Write(version.Length); w.Write(version); return buffer.ToArray();
            }
        }
        internal static TgpioInformation DecodeInformation(byte[] data, out BrokerAccess access)
        {
            if (data == null || data.Length < 68 || data.Length > 196) throw new InvalidDataException("Invalid TGPIO information response.");
            using (var r = new BinaryReader(new MemoryStream(data), Encoding.UTF8))
            {
                if (r.ReadUInt32() != 1) throw new InvalidDataException("Unsupported TGPIO response version.");
                access = (BrokerAccess)r.ReadUInt32();
                var info = new TgpioInformation { Features = (TgpioFeatures)r.ReadUInt32() };
                uint hypervisor = r.ReadUInt32();
                if (hypervisor > 1 || (access & BrokerAccess.Read) == 0 || ((int)access & ~7) != 0)
                    throw new InvalidDataException("Invalid TGPIO access or platform flags.");
                info.HypervisorPresent = hypervisor != 0;
                info.ArtFrequencyHz = r.ReadUInt64(); info.TscNumerator = r.ReadUInt32(); info.TscDenominator = r.ReadUInt32();
                info.TscAdjust = r.ReadUInt64(); info.BlockCount = r.ReadUInt32();
                if (r.ReadUInt32() != 0 || info.ArtFrequencyHz == 0 || info.BlockCount < 1 || info.BlockCount > 2 ||
                    info.TscNumerator == 0 || info.TscDenominator == 0) throw new InvalidDataException("Invalid TGPIO hardware information.");
                info.Addresses = new[] { r.ReadUInt64(), r.ReadUInt64() };
                int length = r.ReadInt32();
                if (length < 0 || length > 128 || length != data.Length - r.BaseStream.Position)
                    throw new InvalidDataException("Invalid TGPIO version length.");
                info.DriverVersion = new UTF8Encoding(false, true).GetString(r.ReadBytes(length));
                return info;
            }
        }
        internal static byte[] EncodeSnapshot(TgpioSnapshot s)
        {
            using (var buffer = new MemoryStream())
            using (var w = new BinaryWriter(buffer))
            {
                uint mask = 0;
                foreach (TgpioCapture c in s.Captures) if (c != null) mask |= 1u << (int)c.Block;
                w.Write(1u); w.Write(mask); w.Write((ulong)s.ObservedUtc.ToFileTimeUtc());
                w.Write(s.CrossTimestamp.TscBefore); w.Write(s.CrossTimestamp.TscAfter);
                w.Write(s.CrossTimestamp.SystemFileTime); w.Write(s.CrossTimestamp.ArtCycles);
                for (int i = 0; i < 2; i++)
                {
                    TgpioBlockStatus b = s.Blocks[i];
                    w.Write((uint)b.Direction); w.Write(b.Control); w.Write(b.Compare); w.Write(b.Interval);
                    w.Write(b.EventCount); w.Write(b.TrackedHigh ? 1u : 0u); w.Write(0u);
                }
                for (int i = 0; i < 2; i++)
                {
                    TgpioCapture found = null;
                    foreach (TgpioCapture c in s.Captures) if (c != null && c.Block == i) found = c;
                    w.Write(found == null ? 0 : found.EventCount); w.Write(found == null ? 0 : found.ArtCycles);
                    w.Write(found == null ? 0 : found.TscNow); w.Write(found == null ? 0 : found.SystemFileTime);
                }
                return buffer.ToArray();
            }
        }
        internal static TgpioSnapshot DecodeSnapshot(byte[] data)
        {
            if (data == null || data.Length != 192) throw new InvalidDataException("Invalid TGPIO snapshot length.");
            using (var r = new BinaryReader(new MemoryStream(data)))
            {
                if (r.ReadUInt32() != 1) throw new InvalidDataException("Unsupported TGPIO snapshot version.");
                uint mask = r.ReadUInt32();
                if ((mask & ~3u) != 0) throw new InvalidDataException("Invalid TGPIO capture mask.");
                var result = new TgpioSnapshot { ObservedUtc = DateTime.FromFileTimeUtc(checked((long)r.ReadUInt64())),
                    Blocks = new TgpioBlockStatus[2], Captures = new TgpioCapture[2] };
                result.CrossTimestamp = new TgpioCrossTimestamp { TscBefore = r.ReadUInt64(), TscAfter = r.ReadUInt64(),
                    SystemFileTime = r.ReadUInt64(), ArtCycles = r.ReadUInt64() };
                for (uint i = 0; i < 2; i++)
                {
                    var b = new TgpioBlockStatus { Block = i, Direction = (TgpioDirection)r.ReadUInt32(), Control = r.ReadUInt32(),
                        Compare = r.ReadUInt64(), Interval = r.ReadUInt64(), EventCount = r.ReadUInt64() };
                    uint high = r.ReadUInt32();
                    if ((uint)b.Direction > 2 || high > 1 || r.ReadUInt32() != 0 ||
                        (mask & (1u << (int)i)) != 0 && b.Direction != TgpioDirection.Input)
                        throw new InvalidDataException("Invalid TGPIO block state.");
                    b.TrackedHigh = high != 0; result.Blocks[i] = b;
                }
                for (uint i = 0; i < 2; i++)
                {
                    var c = new TgpioCapture { Block = i, EventCount = r.ReadUInt64(), ArtCycles = r.ReadUInt64(),
                        TscNow = r.ReadUInt64(), SystemFileTime = r.ReadUInt64() };
                    if ((mask & (1u << (int)i)) != 0) result.Captures[i] = c;
                }
                return result;
            }
        }
    }
}
