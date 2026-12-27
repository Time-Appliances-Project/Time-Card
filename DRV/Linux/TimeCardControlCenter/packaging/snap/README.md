# Time Card Studio for Linux

This Linux preview runs on amd64 with snapd. It includes the Rust GTK dashboard,
terminal UI, Python GTK instrument windows and the desktop timing workspace
in an embedded WebKit view. The workspace uses a private loopback session.
An external browser is unnecessary.

## Try the package

For a locally built, unsigned Snap, verify its checksum and install the supplied
file with snapd. The local install flag skips Store signature verification.
Strict Snap confinement still applies.

```sh
sha256sum -c SHA256SUMS
sudo snap install --dangerous ./time-card-studio_0.4.0_amd64.snap
time-card-studio --mock
time-card-studio.tui --mock --plain --page timing-io
time-card-studio.timing --offline
```

Start `time-card-studio` without options to discover local cards. A machine
without a Time Card can still use remote access, timing simulations, log analysis
and compatible NIC hardware clocks. The dashboard mock switch applies to
the dashboard only. Instrument windows identify their own sources.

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

This preview excludes the optional private PTPBox console, research servos and
Time Stick SDK or firmware updater. Linux PHC and PPS operations use the standard
kernel interfaces. Windows-specific TGPIO setup and driver installation are
outside the package. A supported TGPIO driver must already provide a PHC.

## Build

From the Linux dashboard directory of a full project checkout, run
`bash packaging/snap/build.sh` on an amd64 Linux host with Docker and snapd.
The build uses Ubuntu 24.04, Rust 1.93, the locked dependency graph and
the repository's own models and icon. The GNOME 46 and Mesa content snaps
provide the runtime. Native Rust builds without Snap continue to provide
the standalone dashboard and terminal UI.

Run `python3 -B -m unittest discover -s tests` and
`cargo test --locked --all-features`. Check the final package with
`review-tools.snap-review ./time-card-studio_0.4.0_amd64.snap` before upload.
