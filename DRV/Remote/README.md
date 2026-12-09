# Remote Time Card access

Author: Ahmad Byagowi. Support: clk@wiwistamp.com.

This development feature lets a Control Center client read a Time Card hosted
on Windows, macOS or Linux. It uses the macOS development app's existing
protocol-1 JSON-lines helper over an authenticated SSH channel. No network
listener, automatic firewall rule, password storage or host-key bypass is added.
The published Windows Store app 1.53 and hardware setup are unchanged. Windows
client 1.54 is a development build until qualification and Store publication.

## Hardware hosts

Install the native Time Card driver on the host first. Set up SSH key
access and verify the host key with your SSH client. The helper runs with the
SSH account's existing permissions. It never elevates itself or grants access.

| Hardware host | Helper executable | Requirements |
| --- | --- | --- |
| Windows | `TimeCardRemoteBridge.exe` | Windows 11 x64, Microsoft-signed Time Card 1.52 driver, authorized administrator SSH session |
| macOS | `/Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge` | Approved DriverKit extension and signed development Terminal Edition helper |
| Linux | `/usr/local/bin/timecard-remote-bridge` | Python 3, `ptp_ocp`, read permission on the selected `/dev/ptpN`, and sysfs access |

Build the Windows helper with `DRV/Windows/build-gui.cmd release`. It is a
separate development executable and is not included in the existing signed
hardware installer. Production distribution requires its own signing step.
For Linux, install the executable `timecard-remote-bridge` from this directory
at the listed path. Use an absolute custom path while testing without installation.
Writes additionally require the account's normal driver/sysfs permissions and
an explicit `--control` helper session.

## Clients

**Windows development app:** choose **Remote Time Card**, select the host OS,
enter an SSH alias or `user@host`, check the host-side helper path, and Connect.
The remote window pauses local polling. Multiple cards require an explicit
selection. Configuration is off by default; enable reviewed changes before
connecting to use supported actions. Review the target, then type `APPLY`.
Choose **Cancel review** to discard it and resume monitoring. Expired reviews
are canceled automatically; removed cards disable configuration controls.

**macOS development app:** select **Remote Time Card** and choose the host's
helper in connection settings. The compatibility patch in
`macOS-cross-platform.patch` applies to the existing build-89 remote client.
It adds Windows helper-path invocation and advertised-action gating while
preserving the current App Store edition's exclusion of SSH mode.

**Linux GTK or terminal app:**

```sh
timecard-control-center --remote-host user@host --remote-bridge /usr/local/bin/timecard-remote-bridge
timecard-control-center-tui --remote-host user@mac --remote-bridge /Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge --plain
timecard-control-center-tui --remote-host user@windows --remote-bridge 'C:/Program Files/Time Card/Remote Bridge/TimeCardRemoteBridge.exe' --plain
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

Live development qualification has exercised the macOS client and Rust
terminal client against Windows-hosted WiWi revision 02 firmware `0x8011`
and Orolia/Safran ART. Repeated snapshots preserved exact nanoseconds, card
identity and read-only access. Windows WPF fixtures cover all three host
schemas, review cancellation and expiry, removed cards and uncertain writes.
The macOS and Linux SSH helpers have also been checked with no native card
available; that establishes connection and discovery behavior, not physical
hardware qualification on those operating systems. Full hardware coverage
for every client/host combination remains separate release qualification.

The public 1.53 release remains the supported installation until the new
cross-platform build completes hardware qualification and release signing.
