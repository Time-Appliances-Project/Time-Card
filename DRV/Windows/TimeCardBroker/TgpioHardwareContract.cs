// Copyright (c) 2026 Ahmad Byagowi.
using System;

namespace TimeCardControlCenter
{
    internal interface ITgpioLowStop
    {
        bool TryStopLow(uint block);
    }

    internal interface ITgpioHardware : IDisposable
    {
        TgpioInformation Information { get; }
        ulong ArtNow();
        TgpioSnapshot Snapshot();
        void Execute(int operation, byte[] input);
    }

}
