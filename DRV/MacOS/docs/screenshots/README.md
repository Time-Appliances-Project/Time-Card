# Time Card Studio for macOS

## 3D Time Card preview

| Component side | Rear |
| --- | --- |
| ![Time Card model with a Microchip atomic clock](studio-imu-front.png) | ![Rear of the Time Card model](studio-imu-back.png) |

These images show the build 97 SceneKit model at two fixed angles. In
**Sensors and IMU**, drag to orbit and double-click to reset the camera.
Check the motion status before interpreting the pose. See the
[Studio guide](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/DRV/MacOS/README.md) for live and remote use.

## Control Center hardware captures

The earlier screenshots below show builds 74, 73, 72, 71, 70 and 67 under
the original name. They were captured on September 5, 2026 on an Intel Mac Pro
with a classic Meta/Facebook Time Card, driver 28 / ABI v12 and CLI 24.
Open a capture to inspect it at full resolution.

The captures intentionally retain unavailable fields and safety warnings.
PPS frequency lock does not establish UTC validity, and an implemented control
does not prove that every hardware variant or physical setting change has
been validated. See the [parity matrix](../WINDOWS-PARITY.md) and
[trusted-time validation record](../TRUSTED-TIME.md).

## Persistent native serial sessions

Build 74 adds configurable native serial sessions, reviewed UTF-8/hex sends,
and a bounded RX/TX timeline with JSON, CSV and retained-RX binary exports.
This capture shows the disconnected state, not fabricated traffic. The card
is available, but no native serial endpoint is open and no commands were sent.
Virtual-port tests cover RX/TX and failure cleanup on both architectures;
physical adapter validation remains pending. See the
[serial-session contract and validation](../SERIAL-SESSIONS.md).

![Build 74 native serial controls, shown disconnected](control-center-serial-session-build74.png)

## Time Card Control Center and native menu-bar icon

Build 73 displays the Time Card Control Center name in the menu bar and app
header. It retains build 72's solid card silhouette with clock cutouts and rounded trailing
bars, following the supplied design reference. The template uses the same
monochrome tint as the other macOS status icons and has no square backing.
The Dock icon, splash and About artwork remain full color. This capture shows
the unselected icon alongside the neighboring status icons and live Overview.

![Build 73 Time Card Control Center name, monochrome menu-bar icon and live Overview](control-center-renamed-build73.png)

## Welcome and About

Build 70's startup artwork is also available from About. This is the persistent
About window, showing the same design with version/build and live connection
status. The startup splash itself dismisses after about 2.4 seconds. The full-color
menu-bar logo in this older capture was replaced by the template above. Build 73
also removes the OCP prefix from the splash title.

![Build 70 welcome design shown in About](control-center-welcome-build70.png)

## Menu-bar status and PPS profiles

Build 70 shows the borderless Time Card mark and its native status menu above
a seven-setting profile preview. Both PPS cores are included; the preview has
zero changes. The menu explicitly distinguishes clock-core lock from invalid
UTC and states that macOS clock discipline is disabled.

![Build 70 menu-bar status and unchanged PPS profile preview](control-center-menu-profiles-build70.png)

## Time Synchronization

Continuous GNSS observation, exact receiver UTC/TAI evidence, qualification
reasons, time-service conflict detection and evidence export. This capture is
after Stop: PHC UTC remains invalid, no GNSS bytes were received, and system-clock
steering is disabled. The unavailable values are the actual hardware state.

![Time Synchronization, build 67: PPS lock with invalid PHC UTC and no qualified receiver time](control-center-time-sync-build67.png)

## Live overview

Raw PHC seconds, host sampling time, PCI identity, ABI and capability-aware
workspaces. The chart measures the host sampling window, not clock offset or
absolute time accuracy.

![Overview, build 67: live raw PHC telemetry and sampling-window history](control-center-overview-build67.png)

## PPS timing engines

The Generators page shows the real PPS 1.2 cores: output enabled at 100 ms,
input measured at 80 ms, both active high, input cable delay 0 ns. Unsupported
status/delay fields and optional counters remain explicitly gated. No PPS
settings were changed to obtain this screenshot. See the
[PPS register and validation contract](../PPS-ENGINES.md).

![PPS timing engines, build 67: version-aware readouts and guarded configuration](control-center-pps-build67.png)

## SA53 atomic clock

Read-only telemetry was refreshed before capture. Atomic physics lock is
present, but PPS input is absent and PPS discipline is not locked. The inactive
phase history is not filled with fabricated zero samples. Identity, alarms
and reviewed control actions are visible; no oscillator setting was changed.

![SA53, build 67: atomic lock with missing PPS input and guarded controls](control-center-atomic-clock-build67.png)

## Motion and environmental sensors

Real BNO08x fused orientation and linear acceleration, a low-rate vibration
trend, and environmental readings. The visible fusion accuracy is
**Unreliable**; this is not a calibrated chassis pose. This is not a high-rate
vibration spectrum or a calibrated vibration analyzer. Motion acquisition was
stopped after capturing the image.

![Motion, build 67: quaternion-driven 3D orientation, low-rate vibration and sensor telemetry](control-center-motion-build67.png)

## Earlier captures

Retained for historical comparison, not presented as the current build:

- [Build 71 outline menu-bar icon](control-center-template-icon-build71.png)
- [Build 72 silhouette menu-bar icon before the app rename](control-center-silhouette-icon-build72.png)
- [Build 65 SA53 workspace](control-center-atomic-clock-build65.png)
- [Build 65 live BNO08x motion](control-center-live-motion-build65.png)
- [Earlier overview](control-center-overview.png)
- [Earlier GNSS and UART workspace](control-center-gnss-uart.png)
- [Earlier LEDs and sensors](control-center-leds-sensors.png)
- [Earlier profiles and diagnostics](control-center-operations.png)

Return to the [macOS guide](../../README.md).
