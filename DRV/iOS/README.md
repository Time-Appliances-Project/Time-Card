# Time Card Studio for iPhone and iPad

The SwiftUI companion displays clocks, GNSS, motion, board sensors and SA53 or ART mRO-50 diagnostics. It works offline in Demo, with a read-only gateway or with a direct Windows companion. The Time Card connection cannot adjust the oscillator, change host time, start PTP, flash hardware or send arbitrary commands. The optional SA53 query uses the local serial port as described below.

The separate **Time Stick** tab controls a directly attached USB device, including PTP, PPS, GNSS and supported signed firmware operations. No PC pairing is required. On iPhone, Servo lab is now under Logbook. See the [Time Stick guide](../TimeStick/README.md).

## Run in Xcode

Before the first build, run `npm ci --ignore-scripts` in `DRV/TimeStick`. Xcode builds the offline workspace from those dependencies.

1. Open [TimeCardStudio.xcodeproj](TimeCardStudio.xcodeproj) in Xcode. Keep the sibling `DRV/Models` and `DRV/MacOS/App` directories in place for the shared model, textures and motion code. Choose the TimeCardStudio scheme and an iPhone or iPad running iOS or iPadOS 17 or newer.
2. For a physical device, use your own signing team and a unique bundle identifier. The simulator needs no provisioning. Run the app.
3. The **Demo** badge identifies synthetic data. Change the selected clock, drag a chart to inspect samples, and save a trace to Logbook. The iPad sidebar lists clocks and tools.
4. In Servo lab, compare PI, linear regression and Kalman estimators under the same deterministic drift and noise. Save a simulation to compare it later. The experiment has a 500 ppb correction limit.
5. In Logbook, import a CSV with header `time_s,te_ns` or a classic Ethernet pcap. Hold a record to delete it. Open it to inspect and share the original measurement series.

## 3D card and IMU

Open **Clocks > 3D & IMU**. Without a connection, the model starts with **This iPhone** on iPhone and **Simulated card** on iPad. With a connection, it starts with **Time Card** on both devices. The **Clocks** badge describes timing, not motion. **LIVE CARD** requires a recent reading from the selected card. Check the host under the chip for **Direct** (current Windows helper) or **Via gateway** (relay or legacy host).

Use **IMU source** to change the source:

- **This iPhone** or **This iPad** uses the device's motion sensors, even without a gateway. Allow motion access if asked. Tilt the device to move the model. The app keeps these readings on the device and stops sampling when paused, when you leave the view or when the app is in the background.
- **Simulated card** runs offline in Demo. Choose it to preview the model in the iPhone simulator or without motion sensors. Reduce Motion keeps the demo still.
- **Time Card** appears when connected. Select the clock attached to your card. The model follows that card's orientation at the gateway polling rate. A missing or stale sample shows a reference pose without readings.

Drag to rotate the view, pinch to zoom or tap **Flip** to inspect the other side. **Reset** or a double tap recenters the view. These controls do not change the readings. Roll, pitch and yaw use sensor axes. The table shows available X/Y/Z values for acceleration, linear acceleration and gravity (m/s²), rotation (°/s) and magnetic field (µT). Temperature and calibration appear when supplied.

## Card instruments

Try all three views offline in Demo. For live hardware, update the [Windows mobile host](Gateway/WindowsHost/README.md) and keep the same pairing files. The PC needs a compatible Studio bridge and the corresponding hardware.

**Choose the card, not the oscillator.** The address in **Direct** identifies the PC. Use **Switch** on the card below it to select the board for Clocks and GNSS. The label shows the oscillator and last six digits of the service ID. **Connect** shows the full ID. Switching clears sky positions, oscillator snapshots and board readings. The app starts on the primary card when reconnecting.

With a second ART configured, the helper needs `-art-instruments` for ART timing, GNSS and sensors. Otherwise the ART choice is labeled **Atomic only**. An ART without a NAV-SAT stream or board sensors will not borrow the primary card's data. In Demo choose WiWi for GNSS, sensors and SA53, or Orolia/Safran ART for mRO-50.

- **GNSS**: inspect receiver status, filter the sky map by constellation and tap a satellite or signal bar for azimuth, elevation and signal strength. The direct host consumes UBX NAV-SAT on UART 0 while this tab is open. Pause other readers. The app checks advancing reports and briefly polls at one-second intervals during acquisition. A prior verified map can remain visible as **History**. If no new positions appear, confirm **Direct** and the PC address, check receiver output and the card UART rate (115200 on the tested WiWi setup), then tap **Retry sky map**. No receiver settings change.
- **Clocks > Sensors**: tap a measurement to chart recent values. The app keeps the last valid reading per channel, with its receipt time and a clock icon when no longer current. A gap does not insert a zero or duplicate a sample. Card or connection changes clear this history.
- **Clocks > Atomic**: only the selected card's oscillator and internal diagram appear. Tap the diagram to enlarge it.
  - **MAC · SA53** requires the host's optional `-sa53` flag. Pause other UART 2 readers, then select **Read SA53 > Read once**. This sets the local UART to 57600 baud, clears pending serial bytes and queries status once. Internal lock, discipline lock and PPS detection are distinct. Phase requires PPS, inactive jam sync and either disciplining or phase metering. A snapshot becomes history after 15 seconds.
  - **ART · mRO-50** reads the FPGA bridge while visible. Fine, coarse and temperature are raw codes, not physical units. Paired PPS phase requires an enabled meter and a valid measurement. No SA53 commands are sent to ART.

**Clocks > Timing** also shows the active reference, SMA routes and counter status when reported. Older hosts retain their existing features.

## Connect a real host

For a direct connection on Windows, run the [Windows mobile host](Gateway/WindowsHost/README.md) on the PC that contains the cards. The phone connects to that PC over HTTPS. No Mac or SSH relay is needed.

Open **Connect** on Wi-Fi. The Windows helper announces its private address to configured phones only. Select the PC if several appear. Copy its private pairing code using a trusted transfer, then tap **Paste** under **Paste & Connect**. Allow Local Network access if asked. A successful pairing opens **3D & IMU** and reconnects on launch. Discovery is optional: if no PC appears you can still use Paste. Use **Enter pairing code manually** for a different host. The app verifies the pinned certificate and a snapshot before replacing the saved pairing.

For a gateway combining multiple hosts, run the Python gateway on a trusted Mac or Linux host with Python 3.10+, OpenSSH and OpenSSL 3 on PATH. Use SSH aliases that already work in batch mode with verified host keys. SSH private keys remain on that computer. The gateway caches the most recent snapshot for one second.

For a local simulator test, run these commands from this directory.

```sh
python3 Gateway/studio_gateway.py --linux timing-host --windows card-host --check
python3 Gateway/studio_gateway.py --linux timing-host --windows card-host
```

Use either source or both. The Linux account needs read access to the PHC devices. Prefer a host account in its clock-reader group. The optional `--sudo` flag runs the fixed measurement probe via noninteractive sudo on an already authorized lab machine. Do not grant a general sudo rule for Python. Windows requires the [Time Card remote bridge](../Remote/README.md) in read-only mode. Its SSH alias must resolve the bridge executable. Use `--bridge` for the installed Studio bridge shown below or an alternate path without spaces.

For card motion, add `--imu` to the gateway command. For example, run `python3 Gateway/studio_gateway.py --linux timing-host --imu --check` and look for an `imu` object on the expected clock. Keep `--imu` and omit `--check` when starting the gateway. This enables read-only sensor queries with each new snapshot, even when the app is on another tab. Without the flag, the gateway skips sensor queries.

- Linux requires one readable BNO055 or BNO08x IIO sensor on the same PCI card as the PHC, with a scalar-first (W, X, Y, Z) `in_rot_quaternion_raw`. Vector channels need their scale attributes.
- Windows requires a read-only bridge advertising both `imu-read-v1` and `Fused IMU`. Older bridges still provide clock readings. The gateway does not start or configure IMU reporting.

If the Windows executable on PATH only returns clock data, use the IMU-capable Studio bridge explicitly:

```sh
python3 Gateway/studio_gateway.py --windows card-host --imu --check \
  --bridge 'C:\Program Files\Time Card Studio\Remote Bridge\TimeCardRemoteBridge.exe'
```

On a multi-card host, find the clock with the expected name and IMU. For example, if its ID is `pci-12345`, add `--windows-service 12345` to the command to request only that card. The gateway will not substitute another Windows card if the chosen card becomes unavailable.

For a physical device, add `--bind` followed by the gateway computer’s specific private IPv4 address. Keep both devices on a trusted local network. The default is loopback only. Use `--port` to change port 9462. The service needs no Internet-facing port forwarding.

1. In the gateway terminal, copy the contents of the private pairing file. On macOS use `pbcopy < ~/.timecard-mobile/pairing.txt`.
2. On the phone or tablet, select **Connect**, then **Enter pairing code manually**. Paste the entire code and tap **Verify and connect**. Allow local network access. Keep the gateway running while you monitor.
3. A green Live badge indicates current gateway data. It is independent of hardware lock. Offline values are historical. Pausing, closing or backgrounding the app suspends polling. Switching gateways clears in-memory history.
4. Use **Forget pairing** to delete the saved Keychain item. Stop the gateway with Control-C. Restart with `--rotate` to invalidate a shared code or renew the 180-day certificate. Pair again after rotating.

Treat the code as a credential. Anyone with that code and network access to the gateway can read the configured measurements. It includes a certificate fingerprint and a random access token. The client verifies the paired certificate, denies redirects and stores the code only in this device’s Keychain. Do not publish, log or email it.

## Interpreting measurements

- A clock reading is the PHC minus the midpoint of its own host’s system-time bracket. Different hosts may use different epochs. Apply a whole-second correction only when the timescale is known. A clock reading before 2000 is marked **Epoch unset** and excluded from statistics.
- A narrow bracket does not guarantee clock accuracy. Mobile packet delivery and display updates are independent of the measurement instant. Drift is a least-squares slope in ns/s, numerically equal to ppb. The phase alarm uses absolute corrected phase. Alerts are in-app only.
- With the Python gateway, **GNSS** shows the gateway's NMEA feed independently of the PHC selection. For satellite positions, provide `--nmea /path/to/current.log` with a live, checksummed GSV feed. Signal strength does not establish that a satellite was used for a fix.
- Logbook accepts 2 to 10,000 increasing phase samples in a CSV up to 2 MB. For at least five samples spaced within 2% of their mean interval, it displays maximum time interval error and overlapping Allan deviation at powers of two. These are exploratory statistics.
- Classic Ethernet captures up to 8 MB support PTP v2 over Ethernet or UDP/IPv4, including VLAN tags. The analyzer chooses the busiest Sync stream by domain and source port identity. It counts matching Follow_Up messages by sequence and shows domain-wide delay message totals. The chart uses the last 10,000 Sync gaps relative to the stream median. Packet spacing cannot establish end-to-end PPS accuracy.

## Checks

```sh
mkdir -p .build
python3 -B Tests/test_gateway.py
xcrun swiftc -parse-as-library Studio/Link.swift Studio/CardDiscovery.swift Studio/Telemetry.swift Studio/CardReadings.swift ../MacOS/App/AtomicClockModels.swift Studio/Measurements.swift Studio/IMUReading.swift ../MacOS/App/MotionModels.swift Tests/Checks.swift -o .build/checks
.build/checks
xcodebuild -project TimeCardStudio.xcodeproj -scheme TimeCardStudio -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/sim CODE_SIGNING_ALLOWED=NO build
```

The optional argument to `.build/checks` points to the December 20 two-host validation folder containing `loop.pcap` and `phase.csv` with 1,552 Sync messages and 78 pulse pairs. No credentials or lab captures are included in this repository.
