# Time Card drivers and applications

Install a driver on the computer that hosts the card. A remote viewer can use
the host’s existing driver through [Remote Time Card](Remote/README.md).

| Platform | Local hardware | Application |
| --- | --- | --- |
| [Windows 11 x64](Windows/README.md) | KMDF driver and [hardware broker](Windows/TimeCardBroker/README.md) | [Time Card Studio](Windows/TimeCardControlCenter/README.md) for PCIe cards and [motherboard TGPIO](Windows/TimeCardControlCenter/TGPIO.md) |
| [macOS](MacOS/README.md) | PCIDriverKit extension and diagnostic CLI | SwiftUI app for local telemetry and controls. The [build 97 preview](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/DRV/MacOS/README.md) adds remote access and timing tools. |
| [Linux](Linux/README.md) | PTP hardware clock driver, kernel build files and SPI patches | Rust/Relm4 Control Center and SSH host support |
| [iPhone and iPad](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/DRV/iOS/README.md) | Read-only gateway on a Mac or Linux host | Development companion for monitoring, servo simulations and capture analysis |

See the [3D Time Card](../README.md#3d-time-card) for the desktop IMU view.
For PTP and PHC experiments on a Linux timing host, use the
[timing workspace](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/Software/TimingStudio/native/README.md).
