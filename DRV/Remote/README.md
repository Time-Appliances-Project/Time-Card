# Remote Time Card access

Author: Ahmad Byagowi. Support: clk@wiwistamp.com.

Use **Remote Time Card** in Time Card Studio to reach a card on Windows,
macOS or Linux over SSH. The host runs its native driver and a helper. The
client needs no local PCIe driver. Start read-only and verify the selected
card before requesting any change.

Choose a different connection when the data source changes.

- For Linux network interfaces, PTP roles and clock comparisons, use
  [Timing host](../../Software/TimingStudio/native/README.md) in the desktop preview.
- For read-only iPhone or iPad monitoring, connect directly to the
  [Windows mobile host](../iOS/Gateway/WindowsHost/README.md) for one card,
  or pair the [multi-host gateway](../iOS/README.md#connect-a-real-host).
  The phone needs no SSH credentials.

See [ADVA X1 and X2 monitoring](../ADVA.md) for driver requirements,
read-only Linux snapshots and PCI identification before driver installation.

## Hardware hosts

Install the native Time Card driver on the host first. Set up SSH key
access and verify the host key with your SSH client. The helper runs with the
SSH account's existing permissions. It never elevates itself or grants access.

| Hardware host | Helper executable | Requirements |
| --- | --- | --- |
| Windows | `TimeCardRemoteBridge.exe` | Windows 11 x64, Microsoft-signed Time Card 1.52 driver, authorized administrator SSH session |
| macOS | `/Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge` | Approved DriverKit extension and signed development Terminal Edition helper |
| Linux | `/usr/local/bin/timecard-remote-bridge` | Python 3, `ptp_ocp`, read permission on the selected `/dev/ptpN`, and sysfs access |

Build the Windows helper with `DRV/Windows/build-gui.cmd release`. Store app
1.54.1 packages it under `RemoteBridge/TimeCardRemoteBridge.exe` and registers
its console execution alias; Microsoft signs the containing MSIX after
certification. It is not included in hardware setup 1.53. On a Windows host,
install the app for the SSH account and obtain that account's package-specific
alias in PowerShell:

```powershell
$package = Get-AppxPackage AhmadByagowi.TimeCardControlCenter
Join-Path $env:LOCALAPPDATA ('Microsoft\WindowsApps\' + $package.PackageFamilyName + '\TimeCardRemoteBridge.exe')
```

Enter that absolute alias path in the client or the SSH key's forced command.
The alias activates the console helper with package identity and retains its
stdin/stdout transport. Direct execution of the payload under
`Program Files\WindowsApps` fails with `Access is denied` in a Store install.
The package-specific alias remains stable across app updates and avoids alias
collisions with other packages. If disabled, enable `TimeCardRemoteBridge.exe`
in Windows Settings, Apps, Advanced app settings, App execution aliases.
The Store package has one application entry, with its execution alias assigned
to the console helper. Launch the dashboard from Start or the Store. Scripts
that previously used the `TimeCardControlCenter.exe` Store alias can instead use:

```powershell
Start-Process explorer.exe 'shell:AppsFolder\AhmadByagowi.TimeCardControlCenter_s2byz2h66brw4!ControlCenter'
```

Do not change WindowsApps permissions or move the helper out of its package.
Windows SSH hosting requires an account with an existing enabled administrator
token. The console helper uses that token to open the driver's administrator-only
device interface. Windows SSH tokens carry the NETWORK SID, which the local
hardware broker deliberately denies. The helper does not elevate or relax this
restriction. The packaged desktop UI and limited interactive helper sessions
continue to use the broker. A standard-user SSH session cannot host the Windows
helper with the current hardware setup.
To check an installed host, run `DRV/Windows/tools/test-installed-remote-bridge.ps1`
from ordinary unpackaged PowerShell. Repeat it in the administrator SSH session
that will host the card. The check reads each card three times, verifies package
activation and independent sessions, rejects read-only configuration requests,
and confirms that a missing selected card stays disconnected. It performs no
hardware configuration or access changes.
It does not run automatically,
enable SSH, or configure permissions. A standalone helper distributed outside
that package requires separate signing for production distribution.
For Linux, install the executable `timecard-remote-bridge` from this directory
at the listed path. Use an absolute custom path while testing without installation.
Writes additionally require the account's normal driver/sysfs permissions and
an explicit `--control` helper session.

## Clients

**Windows app:** choose **Remote Time Card**, select the host OS,
enter an SSH alias or `user@host`, check the host-side helper path, and Connect.
The remote window pauses local polling. Multiple cards require an explicit
selection. Configuration is off by default; enable reviewed changes before
connecting to use supported actions. Review the target, then type `APPLY`.
Choose **Cancel review** to discard it and resume monitoring. Expired reviews
are canceled automatically; removed cards disable configuration controls.

**macOS development app:** Open [Time Card Studio build 97](../MacOS/README.md)
and choose **Remote Time Card**. Select the helper for the host operating
system. The separate Remote app and `macOS-cross-platform.patch` were for
build 89. The Mac App Store target excludes SSH mode.

**Linux GTK or terminal app:**

```sh
timecard-control-center --remote-host user@host --remote-bridge /usr/local/bin/timecard-remote-bridge
timecard-control-center-tui --remote-host user@mac --remote-bridge /Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge --plain
timecard-control-center-tui --remote-host user@windows --remote-bridge 'C:/Users/USERNAME/AppData/Local/Microsoft/WindowsApps/TimeCardRemoteBridge.exe' --plain
```

The Linux dashboard and terminal client provide remote observation. Their
existing workspaces display the host's advertised clock, source, SMA and
frequency information. Raw PHC is labeled separately: the client does not
assume UTC/TAI or calculate an offset against its own system clock. The
oscillatord workspace has its own separately configured service endpoint.

## Coverage and connection behavior

Core discovery, card identity, raw PHC, host cross-timestamp window, source,
SMA state and frequency counters use the common schema. Windows hosts support
reviewed source, SMA and frequency changes; Linux hosts support advertised
source and frequency changes. Existing macOS-specific GNSS, atomic-clock,
IMU and serial sessions remain available when that host advertises them.
Unsupported actions stay unavailable. This is not full feature parity between
native drivers. Firmware, EEPROM and host-clock writes are excluded from the
new Windows and Linux helpers.

PHC seconds and 64-bit card IDs are decimal strings, preserving their exact
values. Nanoseconds are bounded to 0..999999999. A missing card is never
replaced automatically, even if another card remains. Each review expires
after two minutes, is bound to its card and SSH process, and can be consumed
once. Host identity and current settings are checked again before writes.
Transport failure stops the connection without reconnect or automatic replay;
inspect an uncertain write outcome before preparing a new operation.

Only the host's hardware sampling bracket is reported as a sampling window.
SSH round-trip duration is transport telemetry, not clock accuracy. Missing
fields remain unavailable. Snapshot exports can contain host and card
identifiers; review them before sharing.

## Windows stream compatibility

The Windows helper reads its native standard-input handle through `FileStream`.
.NET Framework's console stream can stall on the overlapped named pipes supplied
by Windows OpenSSH. The issue reproduces with a plain echo program and is
[documented in Win32-OpenSSH issue 1314](https://github.com/PowerShell/Win32-OpenSSH/issues/1314).
The helper bypasses that console-specific wait; it does not change SSH server
configuration, authentication, or the kernel driver. The frame reader also
accepts one leading UTF-8 preamble, matching the macOS and Linux JSON parsers;
.NET Framework can emit that preamble when initializing redirected input.

## Development checks

- `python3 DRV/Remote/Tests/test_bridge.py`
- `DRV/Windows/tools/test-remote-timecard.ps1` on Windows
- Linux core/TUI `cargo test` and `cargo clippy` with `--no-default-features`
- macOS development app `make check-remote`

Live development qualification has exercised the Windows WPF and macOS
clients against Windows-hosted WiWi revision 02 firmware `0x8011` and
Orolia/Safran ART. The Rust terminal client has also read the Windows-hosted
WiWi. Repeated snapshots preserved exact nanoseconds, card identity and
read-only access. Windows WPF fixtures cover all three host schemas, review
cancellation and expiry, removed cards and uncertain writes.
The macOS and Linux SSH helpers have also been checked with no native card
available; that establishes connection and discovery behavior, not physical
hardware qualification on those operating systems. Full hardware coverage
for every client/host combination remains separate release qualification.

### Windows remote desktop qualification, 2026-12-09

The portable 1.54 client was tested on a second Windows 11 PC without a local
Time Card driver. The hardware host retained Microsoft-signed driver 1.52
and its existing production broker. Tests used a temporary SSH key restricted
to the client address and a forced read-only helper command.

| Check | Result |
| --- | --- |
| Discover two cards without choosing one automatically | Passed |
| Select WiWi and receive repeated exact raw PHC samples | Passed |
| Switch to Orolia/Safran ART and retain its distinct identity and clock | Passed |
| Keep the card picker stable during background refresh | Passed |
| Display telemetry and connection controls at 200% scaling | Passed |
| Export a connected JSON snapshot for each selected card | Passed |
| Disconnect clears live telemetry; reconnect requires a new selection | Passed |
| Read-only helper restriction denies a general remote-shell command | Passed |
| Revoke the temporary authorization and restore the original authorized-keys bytes | Passed |

Both exports reported ABI 15 and an empty telemetry-error list. The test did
not qualify GNSS lock, UTC accuracy or hardware configuration writes. The
temporary client identity was retired, the temporary helper copy was removed,
and the transfer server was stopped after collecting the exports.

The installed Store MSIX candidate also passed the remote-window fixtures,
OpenSSH process launch and repeated bundled-helper reads of both cards under
a normal user token. WACK 10.0.26100.9457 returned overall PASS, including all
required checks and 23 of 24 individual checks. Its optional blocked-executable
check matched instruction bytes spelling `reg` and PNG icon bytes spelling
`cmD`. Byte-level inspection confirmed these are data, with no corresponding
registry-tool or command-shell invocation. Reviewer notes identify the exact
offsets and the intentionally launched Windows OpenSSH process.

See the [Windows installation guide](../Windows/README.md#download-and-install)
for published packages and the distinction between the client and hardware setup.

Windows activation references: [packaging extensions](https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/desktop-to-uwp-extensions#start-your-application-by-using-an-alias) and [console alias schema](https://learn.microsoft.com/en-us/uwp/schemas/appxpackage/uapmanifestschema/element-uap5-appexecutionalias).
