using System;
using System.ComponentModel;
using Microsoft.Win32;

namespace TimeCardControlCenter
{
    internal sealed class TgpioSetup
    {
        internal readonly bool Ready;
        internal readonly string Profile;
        internal readonly string Reason;
        internal bool CanSetUp { get { return !Ready && Profile != null; } }

        private TgpioSetup(bool ready, string profile, string reason)
        {
            Ready = ready;
            Profile = profile;
            Reason = reason;
        }

        // The firmware string is only a hint for the installer. Only the
        // authenticated broker can establish readiness and validate MMIO.
        internal static string LocalBoard()
        {
            try
            {
                return Convert.ToString(Registry.GetValue(
                    @"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\BIOS", "BaseBoardProduct", "")).Trim();
            }
            catch (System.Security.SecurityException) { return ""; }
            catch (UnauthorizedAccessException) { return ""; }
            catch (System.IO.IOException) { return ""; }
        }

        internal static TgpioSetup Check(Func<TgpioAvailability> probe, Func<string> localBoard)
        {
            string board, reason;
            try
            {
                TgpioAvailability result = probe();
                if (!result.Supported && TgpioBoardProfile.FirstAddress(result.Board) != 0)
                    return new TgpioSetup(false, null, "This hardware broker does not recognize " +
                        TgpioBoardProfile.DisplayName(result.Board) + ". Update the broker and Hardware Setup.");
                if (!result.Supported || TgpioBoardProfile.FirstAddress(result.Board) == 0)
                    return new TgpioSetup(false, null, result.Reason);
                if (result.Ready) return new TgpioSetup(true, null, result.Reason);
                board = result.Board;
                reason = result.Reason;
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode == 5)
            {
                return new TgpioSetup(false, null, "The hardware broker denied access. Open Studio from the Windows desktop. " +
                    "If access is still denied, ask an administrator to check your account permissions.");
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode == 2 || ex.NativeErrorCode == 1060 ||
                                            ex.NativeErrorCode == 1062 || ex.NativeErrorCode == 87)
            {
                board = localBoard();
                if (TgpioBoardProfile.FirstAddress(board) == 0)
                    return new TgpioSetup(false, null, "No matching TGPIO profile. Supported motherboards include " +
                        TgpioBoardProfile.Models + ".");
                reason = ex.NativeErrorCode == 87 ? "The installed hardware broker needs an update." :
                    "The local hardware broker is missing or stopped.";
            }
            catch (Exception ex)
            {
                return new TgpioSetup(false, null, ex.Message);
            }
            return new TgpioSetup(false, TgpioBoardProfile.DisplayName(board), reason);
        }
    }
}
