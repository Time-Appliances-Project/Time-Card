// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.ComponentModel;
using System.IO;

namespace TimeCardControlCenter
{
    // One coordinator for all authenticated sessions in this broker process.
    internal sealed class TgpioCoordinator
    {
        internal readonly object Gate = new object();
        internal readonly TgpioSession[] Owners = new TgpioSession[2];
    }
    internal sealed class TgpioSession : IDisposable
    {
        private readonly TgpioCoordinator coordinator;
        private readonly ITgpioHardware hardware;
        private readonly BrokerAccess access;
        private bool closed;
        internal TgpioSession(TgpioCoordinator coordinator, ITgpioHardware hardware, BrokerAccess access)
        {
            this.coordinator = coordinator; this.hardware = hardware; this.access = access;
        }
        internal byte[] Information() { return TgpioProtocol.EncodeInformation(hardware.Information, access); }
        internal byte[] Execute(int operation, byte[] input)
        {
            BrokerAccess required = TgpioProtocol.Validate(operation, input);
            if ((access & required) != required) throw new UnauthorizedAccessException("TGPIO configuration permission is required.");
            TgpioProtocol.CheckFeatures(operation, input, hardware.Information);
            lock (coordinator.Gate)
            {
                if (closed) throw new ObjectDisposedException("TgpioSession");
                if (operation == TgpioProtocol.Snapshot) return TgpioProtocol.EncodeSnapshot(hardware.Snapshot());
                if (operation == TgpioProtocol.Close)
                {
                    Close(TgpioProtocol.U32(input, 0)); return new byte[0];
                }
                if (operation == TgpioProtocol.StopAll)
                {
                    for (uint i = 0; i < 2; i++) if (coordinator.Owners[i] == this) Stop(i);
                    return new byte[0];
                }
                if (operation == TgpioProtocol.Inputs)
                {
                    // Validate and reserve both before changing either input.
                    CheckAvailable(0); CheckAvailable(1);
                    coordinator.Owners[0] = coordinator.Owners[1] = this;
                    try
                    {
                        hardware.Execute(TgpioProtocol.Input, TgpioProtocol.Words(0, 1, TgpioProtocol.U32(input, 0), 0));
                        hardware.Execute(TgpioProtocol.Input, TgpioProtocol.Words(1, 1, TgpioProtocol.U32(input, 4), 0));
                    }
                    catch { StopOwnedBestEffort(0); StopOwnedBestEffort(1); throw; }
                    return new byte[0];
                }
                uint block = TgpioProtocol.U32(input, 0);
                CheckAvailable(block);
                if (operation == TgpioProtocol.Stop || operation == TgpioProtocol.Input && TgpioProtocol.U32(input, 4) == 0)
                    Stop(block);
                else
                {
                    bool previouslyOwned = coordinator.Owners[block] == this;
                    coordinator.Owners[block] = this;
                    try { hardware.Execute(operation, input); }
                    catch
                    {
                        // A failed multi-register arm may already have changed the pin.
                        // Retire it, and release a new lease only after successful stop.
                        if (operation == TgpioProtocol.Input || operation == TgpioProtocol.Output || operation == TgpioProtocol.Pulse)
                            StopOwnedBestEffort(block);
                        else if (!previouslyOwned) coordinator.Owners[block] = null;
                        throw;
                    }
                }
                return new byte[0];
            }
        }
        private void CheckAvailable(uint block)
        {
            if (block >= hardware.Information.BlockCount) throw new InvalidDataException("This TGPIO block is not present.");
            if (coordinator.Owners[block] != null && coordinator.Owners[block] != this)
                throw new Win32Exception(170, "This TGPIO pin is controlled by another app session. Disconnect that session before changing it.");
        }
        private void Stop(uint block)
        {
            hardware.Execute(TgpioProtocol.Stop, TgpioProtocol.Words(block));
            coordinator.Owners[block] = null;
        }
        private void StopOwnedBestEffort(uint block)
        {
            if (coordinator.Owners[block] != this) return;
            try { Stop(block); } catch (Win32Exception) { } catch (IOException) { }
        }
        private void Close(uint retainMask)
        {
            // Only an explicit graceful close may leave an owned output running.
            TgpioSnapshot snapshot = retainMask == 0 ? null : hardware.Snapshot();
            for (uint i = 0; i < 2; i++)
                if (coordinator.Owners[i] == this)
                {
                    if ((retainMask & (1u << (int)i)) != 0 && snapshot.Blocks[i].Direction == TgpioDirection.Output)
                        coordinator.Owners[i] = null;
                    else Stop(i);
                }
            closed = true;
        }
        public void Dispose()
        {
            lock (coordinator.Gate)
            {
                if (!closed)
                {
                    for (uint i = 0; i < 2; i++) StopOwnedBestEffort(i);
                    closed = true;
                }
                hardware.Dispose();
            }
        }
    }
}
