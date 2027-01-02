# Time Card Studio for Linux

**Time Stick** opens the direct USB workspace. The Snap build stages it
automatically. For a standalone build, follow the [Time Stick build and
device guide](../../TimeStick/README.md#linux).

Use the [Linux Snap guide](packaging/snap/README.md) for installation,
clock comparisons, SSH, GNSS calibration, the 3D card and timing experiments.
See [Windows feature coverage](packaging/snap/COVERAGE.md) for hardware requirements and gaps.
The Snap combines a Rust GTK4 dashboard, a Ratatui terminal interface and
desktop instruments. The following instructions cover the standalone Rust
dashboard and terminal builds.

The dashboard defaults to read-only telemetry. It
discovers `ptp_ocp` cards, samples their precision hardware clocks, inventories
timing and FPGA resources, reads standard sensor and LED classes, and monitors
an `oscillatord` protocol v1 endpoint.

## Implemented workspaces

- Overview with precision timing, hardware identity, rolling offset and sample
  window plots, diagnostics, and a bounded session log
- Timing I/O with SMA routing, signal generators, frequency counters, the FPGA
  image contract, and optional PPS, NMEA, ToD, IRIG, and DCF engine attributes
- Sensors and LEDs with PCI-scoped R4006 hwmon, IIO, and LED class telemetry
- GNSS and serial with supervisor state, ToD configuration, capabilities, and
  the card's discovered UART endpoints
- Oscillatord with clock, oscillator, GNSS, antenna, convergence, holdover, and
  control-policy telemetry

Telemetry acquisition never runs on an interface thread. The desktop and
terminal applications use independent workers for card telemetry and the
endpoint-scoped `oscillatord` service. They poll the card once per second and
the service every five seconds. `--mock` provides two simulated cards for
development and demonstrations.

## Terminal interface

Build and run the terminal interface without GTK development packages:

```sh
cargo build --release --no-default-features --features tui \
  --bin timecard-control-center-tui
cargo run --release --no-default-features --features tui \
  --bin timecard-control-center-tui -- --mock
```

It provides Overview, Timing I/O, Sensors, GNSS, oscillatord, and Help
workspaces. Useful keys are:

- Left/Right, `h`/`l`, or Tab to change workspaces
- `1` through `5` to open a telemetry workspace directly
- Up/Down or `j`/`k` to highlight a card, then Enter to select it
- PageUp/PageDown to scroll, `r` to refresh the card, and `o` to refresh the
  service
- `x` to export the structured session log, `c` to clear it, and `?` for Help
- `q`, Escape, or Ctrl+C to quit and restore the terminal

For scripts, CI, SSH automation, or redirected output, use `--plain`. It prints
one complete snapshot with no terminal escape sequences:

```sh
cargo run --quiet --no-default-features --features tui \
  --bin timecard-control-center-tui -- --mock --plain --page timing-io
```

## Linux dependencies

Ubuntu 24.04:

```sh
sudo apt install build-essential pkg-config libgtk-4-dev libadwaita-1-dev \
  linux-libc-dev
```

Debian 12 provides a compatible GTK 4.8 and libadwaita 1.2 baseline. The Rust
toolchain must be 1.93 or newer.

## Build and test

```sh
cargo build --release
cargo test --no-default-features
cargo test --no-default-features --features tui --all-targets
cargo clippy --all-targets --all-features -- -D warnings
```

Run against installed hardware or the simulation:

```sh
cargo run --release
cargo run --release -- --mock
```

Useful development options:

```text
--sysfs-root PATH          Read a fixture tree instead of /sys/class/timecard
--hwmon-root PATH          Read a fixture tree instead of /sys/class/hwmon
--iio-root PATH            Read a fixture tree instead of /sys/bus/iio/devices
--leds-root PATH           Read a fixture tree instead of /sys/class/leds
--oscillatord-host HOST    Monitoring host, default 127.0.0.1
--oscillatord-port PORT    Monitoring port, default 2958
--page PAGE                overview, timing-io, sensors, gnss, or oscillatord
--quit-after MILLISECONDS  Exit after a bounded GUI smoke test
```

The terminal binary also accepts `--page help` and `--plain`.

Core logic can be built and tested on a host without GTK development packages:

```sh
cargo test --no-default-features
```

## PHC access without root

The dashboard must read the Time Card PHC, but it should not run as root. The
included udev rule grants read-only access to `ptp_ocp` clock devices for
members of a dedicated `timecard` group:

```sh
sudo groupadd --system --force timecard
sudo usermod -aG timecard "$USER"
sudo install -Dm0644 packaging/70-timecard-control-center.rules \
  /etc/udev/rules.d/70-timecard-control-center.rules
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=ptp
```

Log out and back in after changing group membership. The rule matches only
devices whose clock name is `ptp_ocp`.

## Clock semantics

The Time Card PHC operates in TAI while Linux `CLOCK_REALTIME` operates in UTC.
The backend prefers the kernel TAI offset from `adjtimex()`, then uses the card
attribute as a guarded fallback:

```text
system_tai = system_utc + utc_tai_offset
phc_offset = phc_tai - system_tai
phc_utc = phc_tai - utc_tai_offset
```

PHC sampling tries `PTP_SYS_OFFSET_PRECISE`, a five-sample
`PTP_SYS_OFFSET_EXTENDED` minimum-window selection, and finally bracketed
`clock_gettime`. Comparing raw PHC TAI directly with `CLOCK_REALTIME` would
produce a false leap-second-sized offset.

## Safety boundary

The standalone dashboard does not open serial ports automatically, write sysfs,
change the system clock, consume timestamp events, access debugfs, or issue
oscillatord control requests. Future writes should use a narrow D-Bus service
with polkit authorization, typed operations, selected-card scoping, readback
verification, and rollback where the device supports it.

Sensor and LED telemetry is scoped to the selected PCI function. Oscillatord
protocol v1 identifies only its configured endpoint, not a particular Time
Card, so that workspace is explicitly labeled endpoint-scoped.

## Install desktop integration

After building the release binary:

```sh
sudo install -Dm0755 target/release/timecard-control-center \
  /usr/local/bin/timecard-control-center
sudo install -Dm0644 packaging/org.opentimeserver.TimeCardControlCenter.desktop \
  /usr/local/share/applications/org.opentimeserver.TimeCardControlCenter.desktop
sudo install -Dm0644 packaging/org.opentimeserver.TimeCardControlCenter.svg \
  /usr/local/share/icons/hicolor/scalable/apps/org.opentimeserver.TimeCardControlCenter.svg
sudo install -Dm0644 packaging/org.opentimeserver.TimeCardControlCenter.metainfo.xml \
  /usr/local/share/metainfo/org.opentimeserver.TimeCardControlCenter.metainfo.xml
```

Install the terminal binary on a headless host after its release build:

```sh
sudo install -Dm0755 target/release/timecard-control-center-tui \
  /usr/local/bin/timecard-control-center-tui
```
