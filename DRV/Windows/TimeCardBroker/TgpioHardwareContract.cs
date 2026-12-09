// Copyright (c) 2026 Ahmad Byagowi.
using System;

namespace TimeCardControlCenter
{
    internal interface ITgpioHardware : IDisposable
    {
        TgpioInformation Information { get; }
        TgpioSnapshot Snapshot();
        void Execute(int operation, byte[] input);
    }

}
