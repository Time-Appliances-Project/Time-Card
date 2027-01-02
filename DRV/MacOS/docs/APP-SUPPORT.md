# Time Card Studio support

Use Time Card Studio on iPhone and iPad to monitor clocks and analyze
recordings. The Mac app supports Time Card diagnostics and configuration.

## Contact

Email [ahmadexp@gmail.com](mailto:ahmadexp@gmail.com) for help with the app
or questions about privacy. Use a subject such as **Time Card Studio
support** and describe the issue and what you expected to happen.

Useful details include:

- App version and build, if available.
- Operating system version and device model.
- Time Card variant, FPGA firmware version and attached peripheral model.
- Steps to reproduce the issue and the exact error message.

Do not send passwords, remote-access credentials or unrelated personal data.
Before sharing screenshots or exported support bundles, inspect them for GNSS
coordinates, hardware serial numbers and private serial messages. A support
bundle is saved locally and is not automatically sent to anyone. Redact details
you do not want to share. Avoid posting private diagnostics in public issues.

## iPhone and iPad

Requires iOS or iPadOS 17 or later. Open **Clocks** or **GNSS** to explore
simulated readings in Demo. Compare controllers in **Servo lab**. To study
your own data, import a CSV or classic Ethernet capture in **Logbook**.
Touch and hold a saved trace to delete it.

In **Clocks > 3D & IMU**, tilt your iPhone to move the model. Without a
gateway, **This iPhone** is the default even when the clocks are in Demo.
Use the **IMU source** menu to try **Simulated card** or, on iPad, to switch
from simulated motion to **This iPad**.

With a gateway connected, the view starts on **Time Card**. Start the
gateway with `--imu` and select the clock for your card.
If the card shows **NO DATA**, check the supported sensors
and bridge requirements in the [setup guide](../../iOS/README.md#3d-card-and-imu).

The **Direct** address identifies the PC. Use **Switch** below it to choose
the card. **Connect** shows the full service ID. WiWi shows SA53 and ART
shows mRO-50. An **Atomic only** label means the Windows host shares just
the second oscillator. Enable `-art-instruments` on that host to share the
second card's timing and supported instruments. A receiver must output
NAV-SAT for a direct sky map. Some cards do not report board sensors.

For the sky map and signal strengths, open **GNSS**. Open **Clocks > Sensors**
to chart measurements or **Clocks > Atomic** for SA53 or ART mRO-50 status.
Tap the diagram to enlarge it. History and Last valid are past readings.
All three have offline examples. Direct readings require a compatible Windows
helper and bridge. Pause other serial readers before using GNSS or SA53.
See [card instruments](../../iOS/README.md#card-instruments) for requirements
and the optional SA53 UART settings.

For live readings, follow the [gateway setup guide](../../iOS/README.md).
For a Windows PC with the direct helper, open **Connect** on Wi-Fi,
copy the trusted PC's private pairing code, and tap **Paste** under
**Paste & Connect**. Check for **LIVE CARD** and **Direct** with the PC's
address. For a Mac or Linux gateway, use **Connect** and **Enter pairing
code manually**. Allow Local Network access when asked.
Keep your pairing code private. The mobile app does not change host clocks.

If live readings stop, check that the gateway is running and reachable,
that Local Network access is enabled in Settings and that polling is
active in the foreground. After a certificate or code rotation, choose
**Forget pairing** and pair again with the new code. A Live badge
indicates fresh data. Check the receiver separately for a GNSS lock.

## Mac requirements and troubleshooting

The app requires macOS 14 or later. Hardware functions need a compatible Time
Card, an appropriate PCIe connection and approval of the Time Card system
extension. Available controls depend on the card, firmware and peripherals.
Offline record review does not require a card.

If no card appears, check the physical connection, driver status in the app,
and any approval request in macOS System Settings. Do not disable system
security protections as a troubleshooting shortcut. On a managed Mac, ask your
administrator whether system extensions are restricted.

If a GNSS or atomic-clock panel has no fresh readings, check the attached
receiver/clock, serial settings and whether another session is using the same
port. Imported records and replays are not evidence of live hardware status.

Automatic LED setup and IMU sampling can make volatile hardware changes.
Disable these preferences before using the app on an installation that must
remain unchanged. Review configuration changes before applying them.

The current app does not discipline the macOS system clock, provide a PTP
network service or perform FPGA firmware updates. Hardware time readings alone
do not certify valid UTC/TAI or traceability.

## Documentation and release status

- [macOS source and documentation](../README.md)
- [Privacy policy](APP-PRIVACY-POLICY.md)

The Mac App Store release is being prepared. Publication of this support page
does not mean that the app or its driver has passed Apple review.
