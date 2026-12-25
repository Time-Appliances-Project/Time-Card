# Time Card hardware access

Author: Ahmad Byagowi. Support: clk@wiwistamp.com.

Get the app from
[Microsoft Store](https://apps.microsoft.com/detail/9NQJ789T89VQ) and the
ASIX-signed installer and service from the
[hardware setup release](https://github.com/Time-Appliances-Project/Time-Card/releases/tag/windows-studio-v1.55.0).
The Store UI uses the local
`TimeCardHardwareBroker` Windows service. The separate administrator-run
Time Card Hardware Setup includes the complete, unchanged Microsoft-signed
TimeCard-OCP 1.52 kernel package and the broker. The MSIX contains neither.
The driver's existing administrator/SYSTEM device ACL remains unchanged.
The app declares `runFullTrust` and does not declare `allowElevation`.

## Authorization

Authenticated local accounts can read status. A non-elevated client can change
hardware only when its process has package family
`AhmadByagowi.TimeCardControlCenter_s2byz2h66brw4` and is the installed UI executable from a signed, machine-staged package protected by SYSTEM or TrustedInstaller,
and its Windows user SID has
an administrator-assigned permission under
`HKLM\SOFTWARE\TimeCard\HardwareBroker`:

- `Operators`: named DWORD value `<user SID> = 1` permits configuration.
- `Maintainers`: the same format permits configuration and sensitive maintenance.
  This includes SPI flash, discipline EEPROM writes, FPGA image contracts, and setting
  the Windows clock from the card.

- `TgpioOperators` permits configuration of TGPIO pins for that user.

Hardware Setup 1.56 defaults to **Keep existing permissions** for both
Time Card and TGPIO. New users can monitor hardware. Confirm the suggested
Windows account before changing its access. Setup uses the current desktop
session and leaves the account blank if it cannot identify the user.

Time Card **Configuration** removes maintenance access for that user.
**Read only** revokes writes for the selected category. Leaving the other
category unchanged preserves its permissions. Policy changes take effect on new connections;
restart the service to terminate existing authorized sessions immediately.
Elevated administrators retain full access. Unelevated portable clients receive
status access only; an administrator can run the portable build directly.

The pipe rejects network and anonymous connections. Its ACL permits byte I/O
but denies ordinary users the right to create a server instance. The client
verifies the pipe server PID against the registered running service before
sending requests and uses identification-only impersonation. Server operations
use fixed schemas and driver interface paths from the current device inventory.
There is no arbitrary IOCTL, file, executable, script, physical address, or
network-listener operation. Frames are bounded to 64 KiB, with 16 active sessions,
8 sessions per account, a 10 second initial request timeout, and a 3 minute idle
timeout. One driver handle belongs to each session, preserving per-card
selection and discipline lease ownership until disconnect.

## Build and package

Run `build-gui.cmd release`, then `tools\test-hardware-broker.ps1` on an
isolated elevated Windows build agent. The service test creates and removes a
temporary standard Windows account and test service. Do not run it on a host
with the installed production broker.

`package-hardware-setup.ps1 -QualificationBuild` builds the lab-only bootstrap
with the pinned signed driver files in `signed\1.52.0.0`. It verifies every
file hash, the Microsoft catalog signature and catalog membership before
embedding them. The qualification bootstrap prominently identifies itself as
unsigned and is unsuitable for public distribution.

For production packaging, omit `-QualificationBuild` and supply
`-SigningCertificateThumbprint` and `-TimestampUrl` for your Authenticode
certificate and timestamp service. The script signs the broker before embedding
it and signs the setup executable afterward. It refuses unsigned production
packaging. This does not alter or resign the Microsoft-signed driver.

## Installation, repair, and removal

Live hardware setup requires Windows 11 x64. Run TimeCardHardwareSetup.exe
as an administrator. Hardware Setup detects PCIe cards and preselects TGPIO
on the supported W890 and Z890 models and the [additional ASUS and ASRock
boards](../TimeCardControlCenter/TGPIO.md#asus-and-asrock-motherboard-coverage).
Setup and the broker check both the address map and the number of blocks.
Hardware Setup 1.55 predates ProArt and the nine additional boards. Uncheck TGPIO
to leave TGPIO alone. Other boards keep their existing driver. Review access
and choose **Install**. Running setup again repairs the installation.
The service runs as LocalSystem because the certified driver restricts access
to SYSTEM and administrators. Executables and policy are protected from normal
user writes. Installation uses versioned service directories, serializes setup,
and rolls back service binaries and policy on failure. Windows driver selection
uses DiInstallDriver without forcing a driver downgrade. The driver package is
retained if a later step fails, avoiding removal from other cards.

Installed Apps exposes repair and removal. Removing the broker stops the
service and removes its authorization policy, while retaining the hardware
driver and unrelated Time Card services. Removing the Store UI never removes
the driver or service. Logs and exported user files are retained.

## Release checks

The released 1.53.0 package passed Windows build and authorization tests,
installer lifecycle checks, packaged app qualification, and all 24 Windows App
Certification Kit tests. The signed production setup passed hardware smoke
checks on WiWi revision 02 firmware `0x8011` and Orolia/Safran ART before and
after a warm restart. Microsoft Store publication is complete. The installer
and embedded service have verified ASIX signatures and trusted timestamps;
the embedded driver matches the returned Microsoft-signed baseline.

For future releases, before distribution: pass native Windows CI and authorization tests, installer
install/repair/removal checks, packaged standard-user telemetry and authorized
controls on WiWi and ART, multi-card switching and warm restart regression,
then the Windows App Certification Kit. Verify signing and hashes of both
artifacts. Submit the MSIX and dependency disclosure for Store review only after
qualification. A source build does not update the published Store package.

## Optional on-demand Store service

The standard Studio 1.56.3 MSIX uses the separately installed broker. To
build the service variant, add `-PackagedBroker` to the existing
`package-control-center-store.ps1` command. It compiles Studio and the
broker together in separate `PackagedBroker` output directories. With
`-SkipBuild`, the native library and remote bridge must already be built.
The service variant has a separate filename and requires Microsoft approval
for `packagedServices` and `localSystemServices` before distribution.

The service starts on a fixed local event and drains after six idle seconds.
The client verifies the service process before sending a request. Startup
retries do not repeat a hardware operation. Neither package includes a
kernel driver. Keep the standard and service packages separate when testing
or preparing a submission. CI builds the service variant for validation only.

### W890 first output after hibernation

The experimental W890 driver 18.0.0.9 can use a wake-time estimate before
the first periodic output. For the qualified 25 MHz pair, the broker
checks the provisional clock status and the most recent local Windows
Power-Troubleshooter S4 record. It forwards only the generation and three
bounded duration fields to the driver. A missing event, stale timestamp
or unsupported driver leaves the standard output path available. No new
pipe operation, device selection, permission or scheduled task is required.

Only the actual requested waveform can validate the clock. The first start
can take several seconds and the initial phase is approximate. Stop both
outputs and retry if the driver stays provisional. Schedule again after
clock recovery if phase matters. Verify edge-sensitive loads independently.

For short W890 waveforms, a graceful stop asks the driver to disable during
a natural low. This avoids a scheduling gap between checking the phase in
the broker and writing the hardware. The optional request uses the same
owned block index. On an unsupported driver the broker retains the existing
stop sequence. Emergency cleanup does not wait. Stop both channels before
starting a new schedule. If a stopped pin retains a tracked high state,
the new driver can reject a start to avoid an early high.

### Coordinating two periodic stops

For driver 18.0.0.4, StopAll and a graceful close with no retention can
plan the final low intervals together. Both pins must belong to the same
session and be running symmetric outputs with an equal 1 to 2 ms period.
Pin 1 must start within the first period of pin 0. The session verifies
the running mode and reload intervals before choosing the final cycle.

The broker waits up to 250 ms for stable clock reads while both pins keep
running. It requires fast ART samples for two periods, then chooses the
next falling edge of pin 0 and adds the phase lag for pin 1. The Windows
performance counter bounds the duration of each device read. Before each
write the broker checks ART again, aiming for the first third of the low
interval. The sample age and phase together must fit within the first
half of low, leaving at least half for the stop request.
A short interruption can defer a write to a later low interval. If the
timing checks fail, the individual stop path remains available. An error
stopping the first pin still triggers an attempt to stop the second.

This is best effort. The driver lacks a common hardware stop command.
The policy does not wait on emergency cleanup or override retention.
