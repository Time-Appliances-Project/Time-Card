// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.ComponentModel;
using System.IO;

namespace TimeCardControlCenter
{
    internal sealed class TgpioClient : IDisposable
    {
        private BrokerConnection connection;
        internal TgpioInformation Information { get; private set; }
        internal BrokerAccess Access { get; private set; }
        internal static TgpioAvailability Probe()
        {
            using (var pipe = new BrokerConnection())
                return TgpioProtocol.DecodeAvailability(pipe.Request(TgpioProtocol.Availability, null));
        }
        internal TgpioClient()
        {
            connection = new BrokerConnection();
            try
            {
                BrokerAccess granted;
                Information = TgpioProtocol.DecodeInformation(connection.Request(TgpioProtocol.Open, null), out granted);
                Access = granted;
            }
            catch (Win32Exception ex)
            {
                connection.Dispose(); connection = null;
                if (ex.NativeErrorCode == 87)
                    throw new Win32Exception(50, "This hardware service does not include TGPIO support. Install the updated Time Card Hardware Setup.");
                throw;
            }
            catch { connection.Dispose(); connection = null; throw; }
        }
        private byte[] Request(int operation, byte[] input)
        {
            BrokerAccess required = TgpioProtocol.Validate(operation, input);
            if ((Access & required) != required) throw new Win32Exception(5, "This Windows account has read-only TGPIO access. Ask an administrator to grant TGPIO configuration in Hardware Setup.");
            if (connection == null) throw new ObjectDisposedException("TgpioClient");
            TgpioProtocol.CheckFeatures(operation, input, Information);
            try { return connection.Request(operation, input); }
            catch (Win32Exception ex) when (ex.NativeErrorCode == 50 && Information.HypervisorPresent &&
                (operation == TgpioProtocol.Output || operation == TgpioProtocol.Pulse || operation == TgpioProtocol.Phase))
            {
                // Earlier brokers reject timed outputs even when the driver advertises support.
                throw new Win32Exception(50, "The hardware service rejected timed output. Check for a Hardware Setup update. Broker 1.55 blocks output when a hypervisor is active.");
            }
        }
        internal TgpioSnapshot Read() { return TgpioProtocol.DecodeSnapshot(Request(TgpioProtocol.Snapshot, null)); }
        internal void SetInput(uint block, bool enabled, TgpioEdge edge)
        {
            Request(TgpioProtocol.Input, TgpioProtocol.Words(block, enabled ? 1u : 0u, (uint)edge, 0));
        }
        internal void SetInputs(TgpioEdge edge0, TgpioEdge edge1)
        {
            Request(TgpioProtocol.Inputs, TgpioProtocol.Words((uint)edge0, (uint)edge1));
        }
        internal void StartOutput(uint block, ulong highCycles, ulong lowCycles, ulong firstEdge)
        {
            using (var data = new MemoryStream()) using (var w = new BinaryWriter(data))
            {
                w.Write(block); w.Write(0u); w.Write(highCycles); w.Write(lowCycles); w.Write(firstEdge);
                Request(TgpioProtocol.Output, data.ToArray());
            }
        }
        internal void Pulse(uint block, ulong widthCycles, ulong firstEdge)
        {
            using (var data = new MemoryStream()) using (var w = new BinaryWriter(data))
            {
                w.Write(block); w.Write(0u); w.Write(widthCycles); w.Write(firstEdge); w.Write(0UL);
                Request(TgpioProtocol.Pulse, data.ToArray());
            }
        }
        internal void Stop(uint block) { Request(TgpioProtocol.Stop, TgpioProtocol.Words(block)); }
        internal void Invert(uint block) { Request(TgpioProtocol.Invert, TgpioProtocol.Words(block)); }
        internal void StopAll() { Request(TgpioProtocol.StopAll, null); }
        internal void ShiftPhase(uint block, long ticks)
        {
            using (var data = new MemoryStream()) using (var w = new BinaryWriter(data))
            {
                w.Write(block); w.Write(0u); w.Write(ticks); Request(TgpioProtocol.Phase, data.ToArray());
            }
        }
        internal void ConfigureWatchdog(uint block, uint milliseconds)
        {
            Request(TgpioProtocol.Watchdog, TgpioProtocol.Words(block, milliseconds, 0, 0));
        }
        internal void Close(uint retainOutputMask)
        {
            if (connection == null) return;
            try { Request(TgpioProtocol.Close, TgpioProtocol.Words(retainOutputMask)); }
            finally { connection.Dispose(); connection = null; }
        }
        internal void Abort()
        {
            BrokerConnection current = connection; connection = null;
            if (current != null) current.Dispose();
        }
        public void Dispose()
        {
            if (connection == null) return;
            try { Close(0); } catch { if (connection != null) connection.Dispose(); connection = null; }
        }
    }
}
