// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Threading;

namespace TimeCardControlCenter
{
    // Acquire, apply and dispose on the owning UI thread. The watchdog can
    // independently release the clock if the UI or a device read stalls.
    internal sealed class WindowsClockSlew : IDisposable
    {
        private const string SysInfo = "api-ms-win-core-sysinfo-l1-2-4.dll";
        private readonly object gate = new object();
        private readonly Mutex owner = new Mutex(false, @"Global\TimeCardStudioUtcServo");
        private readonly Timer watchdog;
        private readonly ulong original, increment;
        private ulong applied;
        private bool active, expired, disposed;
        private Exception restoreError;

        internal WindowsClockSlew()
        {
            bool acquired = false;
            try
            {
                try { acquired = owner.WaitOne(0); }
                catch (AbandonedMutexException) { acquired = true; }
                if (!acquired) throw new InvalidOperationException("Another Studio session controls Windows time.");
                CheckService();
                bool disabled;
                if (!GetSystemTimeAdjustmentPrecise(out original, out increment, out disabled))
                    throw new Win32Exception();
                if (!disabled || increment == 0)
                    throw new InvalidOperationException("A Windows frequency adjustment is already active.");
                watchdog = new Timer(Expire, null, Timeout.Infinite, Timeout.Infinite);
            }
            catch
            {
                if (acquired) owner.ReleaseMutex();
                owner.Dispose();
                throw;
            }
        }

        private static void CheckService()
        {
            using (var service = new ServiceController("W32Time"))
                if (service.Status != ServiceControllerStatus.Stopped)
                    throw new InvalidOperationException("Windows Time is active. Use Monitor or Virtual clock.");
        }

        internal static ulong Rate(ulong nominal, double ppm)
        {
            if (double.IsNaN(ppm) || Math.Abs(ppm) > 100 || nominal == 0)
                throw new ArgumentOutOfRangeException();
            return checked((ulong)Math.Round(nominal * (1m + (decimal)ppm / 1000000m)));
        }

        private void CheckOwner()
        {
            bool disabled;
            ulong current, nominal;
            if (!GetSystemTimeAdjustmentPrecise(out current, out nominal, out disabled))
                throw new Win32Exception();
            if (nominal != increment || (active ? disabled || current != applied : !disabled))
            {
                active = false;
                throw new InvalidOperationException("Windows clock ownership changed. Left the new setting intact.");
            }
        }

        internal void Apply(double ppm)
        {
            CheckService();
            lock (gate)
            {
                if (expired || disposed) throw new InvalidOperationException("Windows clock watchdog expired.", restoreError);
                CheckOwner();
                ulong next = Rate(increment, ppm);
                if (!active || next != applied)
                {
                    SetRate(next, false);
                }
                watchdog.Change(3000, Timeout.Infinite);
            }
        }

        private void Restore()
        {
            if (!active) return;
            CheckOwner();
            SetRate(original, true);
        }

        private void Expire(object state)
        {
            lock (gate)
            {
                if (disposed) return;
                expired = true;
                try { Restore(); }
                catch (Exception e) { restoreError = e; }
            }
        }

        public void Dispose()
        {
            lock (gate)
            {
                if (disposed) return;
                disposed = true;
                watchdog.Dispose();
                try { Restore(); }
                finally { owner.ReleaseMutex(); owner.Dispose(); }
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Privilege { internal uint Count, Low, High, Attributes; }

        private void SetRate(ulong value, bool disable)
        {
            IntPtr token;
            if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) throw new Win32Exception();
            try
            {
                var request = new Privilege { Count = 1, Attributes = 2 };
                long luid;
                if (!LookupPrivilegeValue(null, "SeSystemtimePrivilege", out luid)) throw new Win32Exception();
                request.Low = (uint)luid;
                request.High = (uint)(luid >> 32);
                Privilege prior, unused;
                int size;
                if (!AdjustTokenPrivileges(token, false, ref request, 16, out prior, out size) ||
                    Marshal.GetLastWin32Error() != 0)
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Windows clock control requires an elevated session with system-time privileges.");
                try
                {
                    if (!SetSystemTimeAdjustmentPrecise(value, disable)) throw new Win32Exception();
                    // Record ownership before privilege cleanup, which can itself fail.
                    applied = value;
                    active = !disable;
                }
                finally
                {
                    if (prior.Count != 0 && (!AdjustTokenPrivileges(token, false, ref prior, 16, out unused, out size) ||
                        Marshal.GetLastWin32Error() != 0))
                        throw new Win32Exception();
                }
            }
            finally { CloseHandle(token); }
        }

        [DllImport(SysInfo, SetLastError = true)]
        private static extern bool GetSystemTimeAdjustmentPrecise(out ulong rate, out ulong increment, out bool disabled);
        [DllImport(SysInfo, SetLastError = true)]
        private static extern bool SetSystemTimeAdjustmentPrecise(ulong rate, bool disabled);
        [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
        [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr h);
        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool LookupPrivilegeValue(string host, string name, out long luid);
        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool AdjustTokenPrivileges(IntPtr token, bool disable, ref Privilege state,
            int length, out Privilege old, out int written);
    }
}
