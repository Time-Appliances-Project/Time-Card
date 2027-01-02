# Time Card Studio for Linux

This Linux preview runs on amd64 with snapd. It includes the Rust GTK dashboard,
terminal UI, Python GTK instrument windows and the desktop timing workspace
in an embedded WebKit view. The workspace uses a private loopback session.
An external browser is unnecessary.

## Try the package

The Store beta channel is available from a terminal.

```sh
sudo snap install time-card-studio --channel=latest/beta
snap list time-card-studio
```

The device console requires 0.6.0 or later. Version 0.7.0 adds the
[Time Stick workspace](../../../../TimeStick/README.md#linux) with offline
simulation, local USB timing tools and firmware support.
See [Windows feature coverage](COVERAGE.md) for the test scope.

For a locally built, unsigned Snap, verify its checksum and install the supplied
file with snapd. The local install flag skips Store signature verification.
Strict Snap confinement still applies.

```sh
sha256sum -c SHA256SUMS
sudo snap install --dangerous ./time-card-studio_0.7.0_amd64.snap
time-card-studio --mock
time-card-studio.tui --mock --plain --page timing-io
time-card-studio.timing --offline
```

Start `time-card-studio` without options to discover local cards. A machine
without a Time Card can still use remote access, timing simulations, log analysis
and compatible NIC hardware clocks. The dashboard mock switch applies to
the dashboard and the device console opened from it. Instrument windows identify their own sources.

## Device access

Use a host with the appropriate kernel drivers. The package does not install
kernel modules or grant user permissions on device nodes. Connect only the
interfaces needed for the host.

```sh
snap connections time-card-studio
sudo snap connect time-card-studio:ptp
sudo snap connect time-card-studio:hardware-observe
time-card-studio.clocks --seconds 60
```

The clocks command emits one JSON object per line. It probes precise and extended
timestamp support, then fits read-only PHC phase relative to CLOCK_MONOTONIC_RAW.
This measures relative frequency, with no GNSS lock assumption. Separate device
permissions are required. The desktop should run as a normal user. Strict
confinement may exclude vendor sysfs, IIO or LED files even with these interfaces.
For privileged timing work, select a dedicated Linux host over SSH.

## Instruments

* **Timing workspace** opens the designer, clock and network inventory, servo lab,
  analyzer, logbook and measurements. Select **Clocks & ports** to plan
  comparisons and inspect the selected clock domain. Save designs before closing.
* **Connect to host** opens a card dashboard, reviewed device controls, Windows
  GNSS calibration or Linux timing jobs. Use an existing SSH login with a trusted
  host key. If needed, connect `sudo snap connect time-card-studio:ssh-keys`
  to permit reading SSH keys. Only do this for a trusted package.
  Set an absolute path to the installed Time Card bridge for card operations.
  Linux timing jobs use Python 3 and the LinuxPTP programs on the SSH host.
* For timing changes, enable reviewed control on a dedicated host, or start
  `time-card-studio.timing --control` on a suitably authorized system.
  The session can plan grandmaster, follower, boundary, discipline and PPS jobs.
  Capability checks and operating system permissions still apply. A strict
  Snap cannot set the local system clock or administer the network. Use
  a host with the required permissions. Review the target, client ownership,
  time scale, wiring and pin direction before starting jobs.
* **Clock calibration** compares a local PHC to the raw monotonic clock or
  recomputes phase fits from Windows and macOS calibration CSV files. For
  WiWi capture, use the Windows connection option with a bridge advertising
  gnss-calibration-v1. Review card identities before capture. Wait for the
  restoration result. Imported data alone does not establish GNSS lock.
* **Hardware lab** opens a two-sided 3D model with manual rotation or selected
  IIO gravity tilt, a sky map from local gpsd and SA.53 or mRO-50 diagrams
  alongside local oscillatord v1 status. The selected diagram is illustrative.
  Neither daemon is installed or started by Studio. Card controls list the
  actions advertised by the selected bridge. Linux support covers the source
  and counter interval where permitted. Compatible Windows bridges also offer
  SMA routing. ADVA monitoring is read-only.

The standard build excludes the optional private PTPBox console, research servos and
Time Stick SDK or firmware updater. Linux PHC and PPS operations use the standard
kernel interfaces. Windows-specific TGPIO setup and driver installation are
outside the package. A supported TGPIO driver must already provide a PHC.

## Device console in 0.6.0

Open **Device console** in the desktop sidebar, or try the following commands.

```sh
time-card-studio.console --demo
time-card-studio.console
time-card-studio.console --ssh operator@timing-host
```

For SSH, install the matching Python files on the Linux timing host from
the Linux dashboard source directory. Use Python 3.10 or newer.

```sh
sudo install -Dm0755 studio/card_agent.py /usr/local/lib/time-card-studio/card_agent.py
sudo install -m0644 studio/{device_ops,lab_data,pose,sensor_hub}.py /usr/local/lib/time-card-studio/
```

The client launches a new agent over SSH using the logged-in account.
The agent exposes no network port. It never invokes sudo. Grant write access
only to specific driver attributes the operator may change. The serial
console always accesses the desktop computer. Do not open a port already
managed by gpsd, oscillatord or another reader. Check the serial-port Snap
connection and Unix device permissions.

1. Select a card and inspect the telemetry strip. Click a component to
   open its controls. Choose a metric, scroll to zoom the sample window,
   hover for a timestamp, or freeze the plot while sampling continues.
   CSV and JSON exports contain up to 3,600 readings. A diagnostic ZIP
   includes telemetry and the review log. Inspect it before sharing.
2. Double-click a configurable field, review the target and values, and
   confirm only after checking cabling and clock ownership. Review expires
   after 90 seconds on the host. A readback mismatch requires inspection.
   Compare settings before applying a profile. The batch option verifies
   each change and attempts to restore prior values if an operation fails.
   Check any reported conflicts manually. Outputs, routes and indicators
   require separate review. Windows XML imports cover the clock source and
   selected NMEA settings. XML export includes only the clock source.
3. **Serial & GNSS** accepts a local serial port or a capture up to 4 MiB.
   Match baud rate, parity, word length, stop bits and flow control. UBX NAV-SAT drives the local sky map.
   Query the desired u-blox RAM setting before editing. Message rates use
   navigation cycles. Zero disables the message. The SA.53 normally uses
   57600 baud. Query `device?`, then a specific parameter. Query it again
   if a change does not return a tagged, verified response. Review any request to persist settings separately.
   Confirm antenna status and time pulse wiring before enabling outputs.
4. **TGPIO & firmware** accepts an increasing `timestamp_ns` column or
   paired `start_ns,stop_ns` columns in a common clock domain, one cycle
   per row. Positive cable delay is subtracted from stop minus start.
   Signed phase wraps to the nearest cycle. For actual PHC pin control
   open **Clocks & ports** in the timing workspace. For two outputs use the
   same PHC and period, with independent phase values below that period.
   An image check validates the wrapper and CRC. It cannot authenticate
   firmware or determine bitstream compatibility.
5. **Service lab** reads device windows on the selected card, tests LEDs
   and accesses the ART mRO-50. Pause competing controllers before use.
   Save a coarse setting only after calibration. **Rehearse only** uses
   memory and never touches physical flash. For host programming, stage a
   trusted OCPC image in a root-owned directory under
   `/lib/firmware/time-card-studio`. Use a root-owned file such as
   `timecard.bin` with no group or other write access. Review board, slot
   and hash against the expected image. The host requires devlink and
   access to the matching MTD. Keep power and SSH connected until full
   readback succeeds. On any error inspect the card before rebooting.
6. **3D & vibration** replays a three-second BNO08x capture on the
   textured card. Choose the dedicated idle sensor on mux channel 3.
   Capture temporarily enables the rotation and acceleration reports.
   Use **Export motion** for JSON, or **Record** in Telemetry for a
   continuing JSONL stream of the console metrics.
7. In **Clocks & ports**, specify either a phase or an absolute future
   PHC start second and nanoseconds. **Align once** changes a single
   clock after checking the configured UTC offset, measured uncertainty
   and maximum step. Use an isolated host with no other clock controller.

## Optional instruments

The standard package builds without external instrument assets. For private
testing with authorized components, set `STUDIO_INSTRUMENTS` to a prepared
directory containing `stick/`, `firmware.mjs`, `ptpbox/`, `observer/`,
`research.py` and `PTPBox-LICENSE` as applicable. The build copies only
those components. Check redistribution rights before sharing any such build.
For a connected MIDI stick check `snap connections time-card-studio` and
the user permissions on the raw MIDI device. Connect the `alsa` interface
only when needed. Downloading a verified image does not program a device.
Use `time-card-studio.timing --page boxpage --observe` for read-only
PTPBox monitoring. Use `--page stickpage` for Time Stick.

## Build

From the Linux dashboard directory of a full project checkout, run
`bash packaging/snap/build.sh` on an amd64 Linux host with Docker and snapd.
The build uses Ubuntu 24.04, Rust 1.93, the locked dependency graph and
the repository's own models and icon. The GNOME 46 and Mesa content snaps
provide the runtime. Native Rust builds without Snap continue to provide
the standalone dashboard and terminal UI.

Run `python3 -B -m unittest discover -s tests` and
`cargo test --locked --all-features`. Check the final package with
`review-tools.snap-review ./time-card-studio_0.7.0_amd64.snap` before upload.
