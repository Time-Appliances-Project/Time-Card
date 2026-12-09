// Copyright (c) 2026 Ahmad Byagowi. See ../../LICENSE.
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class TgpioRootDevice {
    [StructLayout(LayoutKind.Sequential)]
    struct DeviceInfo {
        public int cbSize;
        public Guid ClassGuid;
        public uint DevInst;
        public UIntPtr Reserved;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct InstallParams {
        public int cbSize;
        public uint Flags, FlagsEx;
        public IntPtr Parent, Callback, CallbackContext, FileQueue;
        public UIntPtr ClassReserved;
        public uint Reserved;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string DriverPath;
    }

    [DllImport("setupapi.dll", SetLastError=true)]
    static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid cls, IntPtr parent);
    [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool SetupDiCreateDeviceInfoW(IntPtr set, string name, ref Guid cls, string description, IntPtr parent, uint flags, ref DeviceInfo dev);
    [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool SetupDiSetDeviceRegistryPropertyW(IntPtr set, ref DeviceInfo dev, uint property, byte[] value, uint size);
    [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool SetupDiGetDeviceInstallParamsW(IntPtr set, ref DeviceInfo dev, ref InstallParams p);
    [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool SetupDiSetDeviceInstallParamsW(IntPtr set, ref DeviceInfo dev, ref InstallParams p);
    [DllImport("setupapi.dll", SetLastError=true)]
    static extern bool SetupDiCallClassInstaller(uint function, IntPtr set, ref DeviceInfo dev);
    [DllImport("setupapi.dll", SetLastError=true)]
    static extern bool SetupDiBuildDriverInfoList(IntPtr set, ref DeviceInfo dev, uint type);
    [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool SetupDiGetDeviceInstanceIdW(IntPtr set, ref DeviceInfo dev, StringBuilder id, uint size, out uint required);
    [DllImport("setupapi.dll", SetLastError=true)]
    static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("cfgmgr32.dll")]
    static extern uint CM_Get_DevNode_Status(out uint status, out uint problem, uint instance, uint flags);

    const uint EnumSingleInf=0x10000, DoNotCallConfig=0x20000,
               InstallDisabled=0x40000, Quiet=0x800000;

    static void Check(bool result, string operation) {
        if (!result) throw new Win32Exception(Marshal.GetLastWin32Error(), operation);
    }

    static void SetParams(IntPtr set, ref DeviceInfo dev, string inf, bool blockStart) {
        var p = new InstallParams();
        p.cbSize = Marshal.SizeOf(typeof(InstallParams));
        Check(SetupDiGetDeviceInstallParamsW(set, ref dev, ref p), "Get installation parameters");
        p.Flags |= EnumSingleInf | Quiet;
        if (blockStart) p.Flags |= InstallDisabled | DoNotCallConfig;
        else p.Flags &= ~(InstallDisabled | DoNotCallConfig);
        p.DriverPath = inf;
        Check(SetupDiSetDeviceInstallParamsW(set, ref dev, ref p), "Set installation parameters");
    }

    public static string Sizes() {
        return Marshal.SizeOf(typeof(DeviceInfo)) + "," + Marshal.SizeOf(typeof(InstallParams));
    }

    public static string Create(string inf) {
        var cls = new Guid("4d36e97d-e325-11ce-bfc1-08002be10318");
        IntPtr set = SetupDiCreateDeviceInfoList(ref cls, IntPtr.Zero);
        if (set == new IntPtr(-1)) throw new Win32Exception(Marshal.GetLastWin32Error());
        try {
            var dev = new DeviceInfo();
            dev.cbSize = Marshal.SizeOf(typeof(DeviceInfo));
            Check(SetupDiCreateDeviceInfoW(set, "TGPIO", ref cls, "Intel Time-Aware GPIO (TGPIO)", IntPtr.Zero, 1, ref dev), "Create root device information");
            byte[] ids=Encoding.Unicode.GetBytes("ROOT\\TGPIO\0\0");
            Check(SetupDiSetDeviceRegistryPropertyW(set, ref dev, 1, ids, (uint)ids.Length), "Set root hardware ID");
            byte[] disabled=BitConverter.GetBytes((uint)1);
            Check(SetupDiSetDeviceRegistryPropertyW(set, ref dev, 10, disabled, 4), "Set CONFIGFLAG_DISABLED before registration");
            SetParams(set, ref dev, inf, true);
            Check(SetupDiCallClassInstaller(0x19, set, ref dev), "Register disabled root device");
            var id=new StringBuilder(512);
            uint required;
            Check(SetupDiGetDeviceInstanceIdW(set, ref dev, id, 512, out required), "Read created instance ID");
            return id.ToString();
        } finally {
            SetupDiDestroyDeviceInfoList(set);
        }
    }
}
