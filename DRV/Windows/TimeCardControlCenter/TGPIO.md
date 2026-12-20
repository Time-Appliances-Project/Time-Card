# TGPIO in Time Card Studio

Author: Ahmad Byagowi

Time Card Studio includes a motherboard timing workspace alongside the PCIe
Time Card workspaces. It uses the separately installed hardware broker and the
unchanged Microsoft-signed TGPIO-TSync 18.0.0.4 driver. A PCIe Time Card is not
required for TGPIO. Firmware ACPI enumeration is optional.

## ASUS and ASRock motherboard coverage

The board owner tested TGPIO on these nine additional models. The table
separates the signal routing reported in the survey from Windows software
checks. A signal under the BGA does not provide an external header.

| Manufacturer | Windows product name | Survey label | TGPIO access |
| --- | --- | --- | --- |
| ASRock | SP2C741D16-2T | SP2C741D16-2T | Two U.FL connectors |
| ASRock | W790D8UD-1L1N2T/BCM | W790D8UD-1L1N2T/BCM | Two U.FL connectors |
| ASUS | Pro WS W790E-SAGE SE | W790SE | One signal under BGA |
| ASUS | ROG MAXIMUS Z790 EXTREME | Z790 Maximus Extreme | One signal under BGA |
| ASUS | ROG STRIX Z690-I GAMING WIFI | Z690-I | One signal under BGA |
| ASUS | ROG STRIX Z790-G GAMING WIFI | Z790-G WIFI | One signal under BGA |
| ASUS | ROG MAXIMUS Z690 EXTREME | Z690-Extreme | One signal under BGA |
| ASUS | Pro WS W790-ACE | W790-ACE | One signal under BGA |
| ASUS | ROG STRIX Z790-I GAMING WIFI | Z790-I | One signal under BGA |

The two ASRock models use `FE00Dual` with blocks 0 and 1 at `0xFE001210`
and `0xFE001310`. The seven ASUS models below use `FE00Single` with only
block 0 at `0xFE001210`. These mappings come from the owner's tests.
Single-block setup disables the second block. Dual-input TDC requires two blocks.

Only the full listed product names select a board. Matching ignores case and
outer spaces. The ASRock W790D8UD-1L1N is a different model. The
[W790D8UD manual](https://download.asrock.com/Manual/W790D8UD-1L1N2TBCM.pdf)
specifies the two TGPIO headers for the 1L1N2T/BCM variant.

Adapted from the [PTM Readiness table](https://github.com/Time-Appliances-Project/wiki/wiki/PTM-Readiness) by the Open Compute Project Foundation and contributors ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)). Model names are expanded for Windows and grouped by physical access.

## Coverage of the upstream feature overview

The [TGPIO overview](https://github.com/ahmadexp/TGPIO#feature-overview) primarily
describes Linux. The following table records the Windows coverage of each group.
Linux instrument measurements are not Windows qualification results.

| Upstream feature group | Windows support |
| --- | --- |
| Periodic output | Both blocks, symmetric hardware generation, delayed starts, clock-grid alignment and explicit polarity correction. |
| Asymmetric duty | Requires a driver extension. The signed driver accepts equal high and low intervals; the app enforces that limit. |
| One-shot pulse | Requires a driver extension. Pulse controls are disabled unless a driver advertises native support. |
| Timestamp input | Independent directions, rising/falling/both edges, exact raw ART counters, interval/phase traces, CSV exports and gap detection. |
| TDC mode | Selectable Start pin, signed Stop minus Start, latest repeated edge, raw and cable-corrected values, statistics and CSV. |
| PPS sources | Hardware input records through the local broker and timestamp export. Windows does not expose the Linux RFC 2783 device nodes. |
| Clock modes | Raw ART, an adjustable software ART mapping, and Windows UTC pairing for output scheduling. These mappings do not steer the Windows system clock. |
| Discipline | Manual offset/rate calibration for subsequent output arms. Linux clock servos and continuous waveform steering are not included in this signed-driver integration. |
| Precise crosststamps | The Windows driver returns a TSC-bracketed ART/system-time sample. The app reports its pairing-window estimate; this is not the Linux precise-offset ioctl. |
| Observability | Live block state, bounded activity and timestamp logs, statistics, rounding information, skipped-poll counts and input-stall indication. Native output watchdog requires a driver extension. |
| Control Center TUI | A graphical Windows workspace provides configuration, capture, plots and filtered per-feature views. Linux module reload/journal commands do not apply. |
| Calibration and persistence | Manual phase/polarity correction, reviewed loopback phase proposal, cable correction, offset/rate settings and JSON import/export. Saving or importing never arms pins automatically. |

## Compatibility

Open **TGPIO Control Panel**. Studio checks the local hardware broker.
On a configured PC, select **Connect TGPIO** to monitor the pins.

On a supported PC that needs setup, Studio displays the detected motherboard.

- **Offline bundle**. Extract the entire ZIP into a new folder. Open
  `TimeCardStudio.exe`,
  choose **Set up hardware** and approve the Windows administrator prompt
  after checking that the verified publisher is ASIX Electronics Corporation.
  Studio installs the drivers and local broker, then starts monitoring.
  New users have read-only access. Existing permissions stay unchanged.
- **Store app**. Select **Open setup guide**. An administrator runs the
  separate Hardware Setup once. Verify the detected motherboard and choose
  **Install**. Keep the panel open for automatic detection for up to five
  minutes or select **Check and connect** to retry.

Closing the panel cancels automatic connection. A running installation
continues. On a configured PC, use **Connect TGPIO**. The offline app
monitors as a standard user. The Store app can configure pins when an
administrator explicitly grants TGPIO access in Hardware Setup.

Studio never arms pins during setup. The broker verifies the board and
driver addresses before allowing register access. Unsupported boards and
unverified broker connections cannot launch setup.

With the updated Studio and broker 1.56 or later, a Windows hypervisor
no longer prevents hardware output. The signed 1.55 broker still rejects
timed output on these PCs. Check the broker version when updating Hardware
Setup. The installer version alone does not identify the embedded broker.

A hypervisor can affect the mapping between processor timestamps, ART and
Windows time. Verify absolute start times against an external reference.
To check relative phase, align both outputs to the same raw ART grid and
compare their rising edges on a logic analyzer.

### Stopping and restarting periodic outputs

The signed driver remembers the toggle state when a pin stops. If it
stops high, enabling it again can expose that high level immediately,
before the first scheduled edge. **Stop pin**, **Stop my pins**, a normal
disconnect and reapplying a periodic output now check for a low interval
before changing a running output. The broker uses the scheduled first
rise, the symmetric period and fresh ART readings to target a low phase.
It works with periodic outputs scheduled by the current connection.

This is a best-effort check. The signed driver has no atomic stop-on-low
operation. The broker waits up to about 525 ms per pin, including up to
250 ms for slower clock reads on short waveforms. Periods over one
second, an unknown phase, read errors or a timeout can cause a stop at
any phase. Unexpected disconnects and failed arms skip the wait.
Studio warns if the driver tracks a high latch on a
disarmed pin. Do not use **Correct polarity** to reset it. That operation
changes the driver's polarity estimate.

When the first edge matters, check the start and stop on the actual wire.
For a logic analyzer, retain a raw capture and inspect short threshold
recrossings before enabling any glitch filter. On the W890 bench, an
80 ns minimum pulse width is suitable for counting the 500 µs and 500 ms
half cycles used in the 1 kHz and 1 PPS tests. It can hide real short
pulses. Use unfiltered data to assess signal integrity.

## Capture and analysis

A hardware block retains the most recent capture, not a FIFO of every edge.
The application polls it at the configured interval and compares event counters.
When more than one event occurred, it reports overwritten captures and the
observed span, without inventing individual intervals or adding the gap to
jitter statistics. The history limits apply independently to each displayed log.
CSV exports contain the retained rows only.

TDC differences use decimal arithmetic on the original 64-bit ART values before
conversion to nanoseconds. Arrival UTC is observation metadata. It does not
participate in interval or TDC calculations. Resolution is one ART tick per
edge, not an external accuracy guarantee.

## Access and lifecycle

The Store app never opens the kernel device directly. The local service accepts
fixed, validated requests over the existing authenticated pipe. TGPIO
configuration requires its own account grant in Hardware Setup; a Time Card
operator grant alone does not authorize motherboard pin changes.

Pin ownership is exclusive to one broker connection. Arming TDC reserves both
pins before either is changed. Read-only connections and their cleanup do not
change pins owned by other sessions. An unexpected disconnect retires the
session's pins. The explicit Disconnect action can retain outputs when requested;
inputs are still released. Driver power transitions stop output generation.

The installer includes the original signed TGPIO package and its license. TGPIO
installation is optional and restricted to the verified ASUS W890 and Z890 board
profiles. Existing Time Card and TGPIO drivers are not modified by this app update.
The app leaves Windows security and boot settings unchanged.

## Validation

`tools/test-tgpio.ps1` checks analysis, 64-bit serialization, malformed requests,
clock mapping, settings and session ownership using an in-memory hardware backend.
The regular Windows workflow also builds the app, validates the MSIX and tests
installer signing and lifecycle on an isolated runner. Hardware and Store
qualification results must be recorded separately before release.
