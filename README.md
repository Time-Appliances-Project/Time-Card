# Time Card

[Time Card Studio](#time-card-studio) · [App Store](https://apps.apple.com/app/time-card-studio/id6809677829) · [Microsoft Store](https://apps.microsoft.com/detail/9NQJ789T89VQ) · [Windows code signing policy](CODE_SIGNING.md)

<p align="center">
  <a href="https://apps.apple.com/app/time-card-studio/id6809677829"><img width="144" height="48" align="middle" alt="Download Time Card Studio on the App Store" src="https://toolbox.marketingtools.apple.com/api/badges/download-on-the-app-store/black/en-us?size=250x83" /></a>&nbsp;&nbsp;
  <a href="https://apps.microsoft.com/detail/9NQJ789T89VQ"><img width="133" height="48" align="middle" alt="Get Time Card Studio from the Microsoft Store" src="https://developer.microsoft.com/en-us/store/badges/images/English_get-it-from-MS.png" /></a>&nbsp;&nbsp;
  <a href="https://snapcraft.io/time-card-studio"><img width="162" height="48" align="middle" alt="Get Time Card Studio from the Snap Store" src="images/store-badges/snap-store-link.svg" /></a>
</p>

#### Spec revision № 1.0
Time Card is the heart of the [Open Time Server](http://www.opentimeserver.com) Project.

You can find the [IEEE publication](https://ieeexplore.ieee.org/document/9918379) for it.

In addition to the ongoing IEEE PAR ([P3335](https://github.com/ahmadexp/IEEE-3335): Standard for Architecture and Interfaces for Time Card) on this [link](https://standards.ieee.org/ieee/3335/11127/)

This spec can be accessed using http://www.timecard.com  

![Time Card](images/TimecardV9.png)

## Table of Contents
1. [General](#General)
1. [Getting a Time Card](#getting-a-time-card)
1. [Time Card derivatives](#time-card-derivatives)
1. [Form Factor](#Form-Factor)
1. [GNSS](#GNSS)
   1. [Receiver](#Receiver)
   1. [Security](#Security)
1. [Clock](#Clock)
1. [Bridge](#bridge)
   1. [Hardware Implementation](#Hardware-Implementation)
   1. [Software Implementation](#Software-Implementation)
1. [Interfaces](#Interfaces)
   1. [LED](#LED)
1. [Precision](#Precision)
1. [Time Card Studio](#time-card-studio)
   1. [3D Time Card](#3d-time-card)
   1. [Timing workspace](#timing-workspace)
1. [Repository content](#repository-content)
1. [macOS](#time-card-studio-on-macos)
1. [Windows](#time-card-studio-on-windows)
1. [FPGA and UCM coverage](#fpga-and-ucm-coverage-status)
1. [Credits](#credits)
1. [License](#License)

## List of images
List Of Images | Description
------------ | -------------
[Figure 1](#figure-1) | GNSS Receiver
[Figure 2](#figure-2) | Atomic Clock Example
[Figure 3](#figure-3) | Time Card Block Diagram
[Figure 4](#figure-4) | Bridge Block Diagram

## General

Time Server is a critical part of a PTP enabled network. It provides accurate time via GNSS while maintaining accuracy in case of GNSS failure via a high stability (and holdover) oscillator such as an atomic clock. Existing products in the market are often closed sourced and are far from having sufficient features. The Time Card project presents an open source solution via a PCIe card called Time Card which is called Open Time Server.

## Getting a Time Card

Here are 4 options to get your hands on this Time Card.

You can purchase the Time Card with the OCXO daughter card, the NEO-M9N RCB, fully programmed and assembled from Makerfabs. [Makerfabs Time Card](https://www.makerfabs.com/ocp-tap-time-card.html)

You have all necessary source code, BOM, Gerber files and binaries to build it yourself.
Follow these videos to Fabricate Time Cards with PCBWay, and purchase the accessories to assemble them.
* [Time Card PCBWay Fabrication and Assembly](https://www.youtube.com/watch?v=qPRaQU9TBTw)
* [Time Card Accessories](https://www.youtube.com/watch?v=4X3i5tge4S4)

The 3rd option is of course to source and produce the Time Card with the manufacturers you seek out yourself.

## Time Card Derivatives
These are Time Cards made by other companies that are developed with different hardware yet compatible with the architecure and the driver of the Time Card:
* [Safran ART2](https://safran-navigation-timing.com/about-the-atomic-reference-time-card-art-card/) (fully open sourced and available on this [link](https://github.com/Orolia2s/art-card-board))
* [ADVA OSA5400](https://urldefense.com/v3/__https://www.oscilloquartz.com/en/products-and-services/embedded-timing-solutions/osa-5400-timecard__;!!Bt8RZUm9aw!74Qc6wh6_yFfgOhGUCr-rX5q6hd1NxC9HwjI7CwVO24C2SXXuzDXk4W3NjlSOZtTBWtvV11UzSicxA$)

## Form Factor
* Standard PCIe Stand-up Card
* Single Slot - Passive Cooling Solution
 
## GNSS
### Receiver
The GNSS receiver can be a product from ublock or any other vendor as long as it provides PPS output and the TOD using any suitable format.

This is the recommended module:  **u-blox RCB-F9T GNSS time module**

<a name="figure-1"></a>

![GNSS Receiver](https://content.u-blox.com/sites/default/files/products/RCB-F9T_PCBVer-C.png)
   
<p align="center">Figure 1. GNSS Receiver</p>

### Security
There are 2 main attack vectors on GNSS receiver
### Jamming
Jamming is the simplest form of attack. In order to keep operations while under attack the most reliable approach is to perform a long run holdover.  
See more about holdover in the [clock](#Clock) section.

### Spoofing
GNSS authenticity is relevant today. A mechanism to protect against over-the-air spoofing incidents is desirable.
With special equipment it is possible to simulate a GNSS constellation and spoof the receiver. Basic principals to protect against such attack:
* Use high-quality GNSS receivers which verify packet signature
* Disciplining implementations see more in [bridge](#bridge) section should protect against sudden jumps in time and space. For the datacenter use cases jump in space could be completely forbidden.

## Clock
GNSS requires "clear sky" to function properly. Moreover there were several historical events of a short term time jumps by some GNSS constallations.
Because of reliability and in combination with the security concerns an additional holdover should be performed by [high quality](https://www.meinbergglobal.com/english/specs/gpsopt.htm) XO. An example could be AC, OCXO, TCXO etc.
In order to perform sustainable operation we recommend to use an AC with a holdover ± 1us or HQ OCXO with a holdover ± 22 µs.

Atomic clock examples:
* [SA5X](https://www.microsemi.com/product-directory/embedded-clocks-frequency-references/5570-miniature-atomic-clock-mac-sa5x)
* [LN CSAC](https://www.microsemi.com/product-directory/embedded-clocks-frequency-references/4518-low-noise-csac-ln-csac)
* [mRO-50](https://www.orolia.com/products/atomic-clocks-oscillators/mro-50)
* [SA.45s](https://www.microsemi.com/product-directory/embedded-clocks-frequency-references/5207-space-csac)

<a name="figure-2"></a>

<p align="center">
<img width="666" alt="microchip-mac-sa5x" src="https://user-images.githubusercontent.com/1751211/132626512-3fded23e-dcad-4325-ba4a-0825a9191dce.png">
<img width="666" alt="orolia-mro-50" src="https://user-images.githubusercontent.com/1751211/132625857-12b92625-4d08-4ae7-be18-f8ff6b79b49d.png">
<img width="555" alt="microchip-mac-sa4x" src="https://user-images.githubusercontent.com/1751211/132625863-4a053483-61bf-4617-9bbe-95c464014563.png">
   
</p>

<p align="center">Figure 2. Atomic Clock Examples</p>



## Bridge

The bridge between the GNSS receiver and the Atomic clock can be implemented using software or hardware solutions. The hardware implementation is preferred and is our end goal.

### Hardware Implementation
Here is one of the examples of hardware implementations.
* FPGA is responsible for most of the functionality
* Exposed /dev/phc and /dev/pps are read by open source software such as ptp4l and chronyd

<a name="figure-3"></a>

<img width="1536" height="864" alt="idea" src="https://github.com/user-attachments/assets/47cd1b4a-8841-4b3f-8b43-d4568c7b8021" />

<p align="center">Figure 3. Time Card Block Diagram</p>

<a name="figure-4"></a>

<img width="1536" height="1183" alt="block1" src="https://github.com/user-attachments/assets/17fe3fc1-3143-4383-9593-61649fe109ed" />

<img width="1536" height="880" alt="block2" src="https://github.com/user-attachments/assets/78ae3161-fc01-4a5d-89b7-2f9a511b97b1" />

<img width="1536" height="680" alt="block3" src="https://github.com/user-attachments/assets/8c2dd9e9-e808-4851-9160-7dddd7ecde35" />

<p align="center">Figure 4. Bridge Block Diagram</p>

### Software Implementation
Software implementation still requires most of the components, however the communication between components is done with user space software:
* GPSd exposing /dev/ppsY and provides TOD via SHM
* FPGA board reads 1 PPS from different sources
* Host daemon monitors the offset and steers oscillator
* phc2sys can copy data between clocks, including between GPSd and Atomic and then Atomic to PHC on the NIC

## Interfaces
* PCIe
    * PCIe x1 (18 pins) generation 1.0 or above on a x4 form-factor
    * Generic, supporting multiple OS versions
    * Exposes PHC device in Linux (/dev/ptpX) as well as PPS (/dev/ppsY)
    * Exposes leap second indicator to a shared memory segment read by chrony/ptp4l
* 1PPS / 10MHz SMA output
* 1PPS / 10MHz SMA input
* IRIG-B input output
* DCF77 input output
* GNSS Antenna SMA input

### LED

An LED should be used to provide externally visible status information of the time card. 

For example:
* Off - card is not powered or not properly fitted
* Solid green - card is powered, GNSS ok, 1PPS/10MHz output ok
* Flashing green - card is in warm-up, acquiring satellites
* Solid red - alarm / malfunction

# Precision
Time card got 4 SMA connectors that can be configured as outputs and outputs for various things such as 10Mhz, PHC, MAC, GNSS, GNSS2, IRIG, DCF for output and 10Mhz, PPS1, PPS2, TS1, TS2, IRIG, DCF for input.  
Using a Calnex Sentinel device are comparing various things. Here we are comparing the 1PPS output (Channel A) and the 10Mhz output (Channel B) from the MAC (SA.53).  
![Initial design](images/MACvs10Mhz.png)


# Time Card Studio

Use Time Card Studio to inspect a precision hardware clock (PHC), check GNSS
reception and follow the card’s orientation. Choose a connection based on
where the hardware is installed.

| What you want to do | Where to start |
| --- | --- |
| Use a local card on Windows 11 x64 | Install [Time Card Studio](https://apps.microsoft.com/detail/9NQJ789T89VQ) and follow the [hardware setup guide](DRV/Windows/README.md#download-and-install). Demo mode works without a card. |
| Measure motherboard timing on Windows | Open **TGPIO Control Panel**. Check [board and installer support](DRV/Windows/TimeCardControlCenter/TGPIO.md) first. No PCIe Time Card is required. |
| Use a Linux desktop or terminal | See the [Linux Snap preview](DRV/Linux/TimeCardControlCenter/packaging/snap/README.md) for local and remote cards, PTP, clock comparisons and timing analysis. |
| Use a Mac | See the [macOS guide](DRV/MacOS/README.md) for local DriverKit access, remote cards and timing experiments in one app. |
| Connect to a card on another computer | Choose [Remote Time Card](DRV/Remote/README.md) and use the host’s SSH helper. Start with read-only access. |
| Monitor from an iPhone or iPad | Download [Time Card Studio from the App Store](https://apps.apple.com/app/time-card-studio/id6809677829) for iOS or iPadOS 17 or later. Try Demo or [pair a read-only gateway](DRV/iOS/README.md#connect-a-real-host) to view live clocks and GNSS data. |

This development branch contains the mobile
app, the two-sided desktop model and the integrated timing workspace. Check the
release notes for the features included in each published package.

## 3D Time Card

Open **Sensors and IMU** on macOS or **Sensors & IMU** on Windows. In the
desktop preview, drag to inspect either side of the board and double-click to
reset the camera. The model follows the IMU’s reported orientation. A reference
pose or demo rotation provides no evidence of live motion.

| Front | Back |
| --- | --- |
| ![Time Card model showing the atomic clock, bracket and SMA ports](DRV/MacOS/docs/screenshots/studio-imu-front.png) | ![Rear of the reference Time Card with the PCIe connector along the lower edge](DRV/MacOS/docs/screenshots/studio-imu-back.png) |

These are renders of the reference model. Component placement and sensor
mounting vary by card.

## Timing workspace

In a desktop build with the [timing engine](Software/TimingStudio/native/README.md),
start offline in **Designer**. Wire a synthetic clock to a filter and a plot,
then compare PI, linear regression and Kalman controllers in **Servo lab**.
For live PHC comparisons, connect **Timing host** to a Linux machine over SSH
and inspect **Clocks & ports** before enabling control. Export traces in
**Logbook** before switching hosts.

The [measurement guide](Software/TimingStudio/MEASUREMENTS.md)
covers phase error, wander, packet captures and reports. Sync packet spacing
alone cannot establish end-to-end PPS accuracy.

# Repository content

* Bill of Materials (parts from Digikey)
* Schematic and PCB of the time card
* [Drivers and applications](DRV/README.md) for Linux, macOS and Windows
* [Host software](Software/README.md) for timing experiments and oscillator control
* The integrated Orolia/Safran [`oscillatord`](Software/oscillatord) source and
  a complete [native Windows service](DRV/Windows/TimeCardOscillatord/README.md).
  Both use the pinned miniCOD 3.6.0 algorithm to discipline an ART mRO-50 from
  GNSS/PHC phase measurements. Windows performs edge-bound GNSS/PHC startup
  alignment, steering, per-card persistence, hot-plug recovery, monitoring, and
  optional qualified Windows Time Service integration directly through driver
  ABI 15, without WSL, `/dev/ptp*`, chrony, or Linux NTP shared memory. It accepts
  only fresh, checksum-valid, iTOW-coherent GNSS epochs and new error-free FPGA
  PPS counters; PHC writes are verified against newer GNSS data. SA5x/SA53
  hardware discipline and safe SA3x monitoring are selected by capabilities on
  other cards.
  u-blox receiver changes remain explicitly opt-in, require CFG-VALSET
  acknowledgement, and persist to battery-backed RAM/flash only through a
  second opt-in. The native session also reports MON-RF antenna state. Optional
  CRC/checksum-validated RTCM3 and UBX-RXM-RAWX/SFRBX data is exposed through a
  protected, local-only, bounded `\\.\pipe\OcpTimeCard.Rtcm.v1` stream, so a
  slow consumer cannot block discipline. W32Time sees only a synchronized,
  bounded cross-timestamp from an eligible locked or holdover-ready source, and
  its provider independently rejects stale or malformed samples. Read-only
  discipline-EEPROM monitoring returns validity, length, SHA-256, and the exact
  binary payload as Base64.
* CAD files for the custom PCIe bracket 

# Time Card Studio on macOS

The [macOS project](DRV/MacOS/README.md) includes a SwiftUI app, a PCIDriverKit
extension and a diagnostic CLI. Use **Time Synchronization** to compare GNSS
observations, receiver epochs and leap-second information. Check the
[trusted-time results](DRV/MacOS/docs/TRUSTED-TIME.md) before interpreting raw
PHC readings as UTC. System-clock steering remains disabled on macOS.

The [build 97 development guide](DRV/MacOS/README.md)
covers local cards, **Remote Time Card** and **Timing workspace** in one app.
The [earlier hardware gallery](DRV/MacOS/docs/screenshots/README.md) records
Intel Mac Pro tests under the former Control Center name.

# Time Card Studio on Windows

[Get Time Card Studio from Microsoft Store](https://apps.microsoft.com/detail/9NQJ789T89VQ)
or use the [offline release](https://github.com/Time-Appliances-Project/Time-Card/releases/tag/windows-studio-v1.55.1).
The signed Time Card driver is **1.52.0.0 / ABI 15**. Available controls depend
on the selected card, its firmware and the account’s permissions.

* Precision-clock telemetry, detail-focused rolling offset graphs, clock-source
  selection, and guarded synchronization in both directions.
* Primary and secondary GNSS status, u-blox F9 timing-receiver configuration,
  decoded GPS/UTC/leap-second messages, and a vendor-style satellite sky map.
* Board-aware atomic-clock control for Microchip MAC-SA53 and the Orolia ART
  mRO-50 FPGA bridge, plus multi-format UART consoles and FPGA NMEA where
  implemented.
* Native oscillator discipline on Orolia/Safran ART: paired GNSS/oscillator PPS
  phase capture, the exact Orolia miniCOD state machine, mRO-50 steering,
  calibration, convergence and holdover state, and verified 24c08 persistence.
  SA53-based and future variants are selected through capability discovery and
  use their hardware discipline interface without touching ART-only registers.
* SMA routing plus four phase-aligned or exact-future-PHC generators and four
  frequency counters, with manual-correct active-high/active-low polarity.
* A version-gated FPGA Engines workspace for the documented PPS master/slave,
  IRIG-B/G master/slave, DCF77 master/slave, and ToD input-parser cores, plus
  safe common-register clock telemetry, smooth and advanced clock controls,
  generator repeat/cable-delay status, and interrupt-backed generator events.
  Core locations come only from the trusted Linux-derived board profiles;
  synthesis-dependent registers and guessed BAR addresses are never probed.
  ABI 15 adds six timestamp channels, a typed static core inventory, PFEC and
  protocol-gated ToD telemetry, ToD Master UTC handling, advanced IRIG fields,
  and an explicit exact-image synthesis contract. The contract revalidates the
  raw image word before every optional access and fails closed after a reflash.
  Contracted clock sources include NTP on Clock 1.8+ and SyncE/dynamic on Clock
  2.7+ when the matching datapath is guaranteed by the bitstream manifest.
  ART retains its published basic timestamp surface but is excluded from
  synthesis-optional access because it has no equivalent static image identity.
* Multi-card Windows enumeration with stable identity, active-card selection,
  rescan/hot-plug handling, and per-card settings in Studio and
  native oscillator service.
* Schematic-aware I2C routing, card identity, automatic/manual RGB status LEDs,
  electrical diagnostics, live environmental sensors, power rails, and a live
  3D orientation view on cards with an IMU. A rolling graph shows the last
  60 sensor read times. See the [two-sided model](#3d-time-card) in the preview.
* A default-on Device Manager subsystem hierarchy, recovery controls, and
  guarded, verified FPGA SPI-flash updates.
* Explicit WiWi Revision 02, Meta/Facebook, Celestica and Orolia/Safran ART profiles
  matching the PCI identities and resource maps in the Linux driver. Celestica
  R4006 support follows its four TCA9546A sensor branches for three LM75Bs, an
  SHT3x, an ICP-10100, and a BNO08x; ART capability detection prevents absent
  Meta-only blocks from appearing as hardware faults.

See the [Windows driver guide](DRV/Windows/README.md) and the
[Time Card Studio guide](DRV/Windows/TimeCardControlCenter/README.md) for build,
installation, safety, and hardware details. The
[native oscillatord service guide](DRV/Windows/TimeCardOscillatord/README.md)
covers the no-WSL service, configuration, monitoring protocol, and optional
W32Time input provider. The
[FPGA core coverage audit](DRV/Windows/FPGA_CORE_COVERAGE.md) maps every manual
in `SOM/FPGA/Doc` to Linux, Windows, and the application.

# FPGA and UCM coverage status

Driver 1.43 / ABI 15 implements every software-feasible gap identified by the
FPGA-manual review and the Universal Configuration Manager audit:

* Six interrupt-backed signal-timestamp channels and four signal-generator
  completion queues, with bounded overflow reporting and exact PHC scheduling.
* Smooth and advanced clock control, including servo factors and logs,
  holdover, aging, outlier filters, rate limiters, revert, and dynamic updates.
* PFEC plus the existing NMEA, UBX, TSIP, and ESIP ToD inputs; optional
  UTC/GNSS telemetry; ToD Master UTC handshakes; and IRIG AM/manual-year fields.
* A typed static core inventory and explicit exact-image synthesis contracts.
  Optional MMIO is rejected for loader, mismatched, reflashed, or uncontracted
  images instead of probing guessed addresses.
* Equivalent fail-closed Linux gates, including PCI-BDF-bound contracts so
  mixed-card systems cannot accidentally apply one image manifest to another
  card.
* Full command-line and desktop configuration, status, event, and
  capability surfaces for the new driver ABI.

The implementation was validated with a warning-free Windows Release build,
WDK code analysis and signability, a warning-free Control Center Release build,
all 16 Windows regression/integration suites, 137 advanced FPGA contract
assertions, the Linux FPGA contract suite, and a final adversarial code audit.
These checks do not replace electrical loopback and signal-integrity testing on
each physical card/bitstream combination. Network-oriented UCM cores and other
blocks without a published Time Card address, interrupt assignment, and
synthesis manifest remain hardware/bitstream work rather than speculative
driver interfaces. See the [coverage matrix](DRV/Windows/FPGA_CORE_COVERAGE.md)
for the exact revision and synthesis gates.

These earlier Windows screenshots show the original Control Center interface.

![OCP Time Card Control Center](DRV/Windows/assets/timecard-control-center.png)

| GNSS receiver and sky map | Sensors and IMU | I2C routing and status LEDs |
| --- | --- | --- |
| ![GNSS receiver workspace](DRV/Windows/assets/timecard-control-center-gnss.png) | ![Celestica sensors and compact 3D IMU workspace](DRV/Windows/assets/timecard-control-center-sensors.png) | ![I2C and LED workspace](DRV/Windows/assets/timecard-control-center-i2c.png) |

![Integrated oscillatord discipline and telemetry workspace](DRV/Windows/assets/timecard-control-center-oscillatord.png)

# Credits
Hereby we would like to thank these individuals who helped with the initiative, archirecture, design, software development, hardware issue maintanance and upgrades.
Individual | Main Contribution
---------------- | -------------
[Mike Lambeta](https://github.com/AlphaBetaPhi)     | Layout and Schematic Design
[Oleg Obleukhov](https://github.com/leoleovich)   | Open Time Server Software
[Jonathan Lemon](https://github.com/jlemon)   | Initial Linux Driver
[Thomas Schaub](https://github.com/thschaub)    | FPGA Design and Code
Joyce Hsu        | Logo Design
[Armando Pinales](https://github.com/armando-jp)  | RCB Boards
[Julian St.James](https://github.com/julianstj1)  | Hardware Upgrade
[Vadim Fedorenko](https://github.com/vvfedorenko)  | Driver Upgrade
[Spencer Burns](https://github.com/spencerburns)    | PCIe Bracket Design
Collin Richardson| Placement Optimization
[Nhan Hoang](https://github.com/nhanhoang83)       | PCIe Bracket Upgrade
[Ahmad Byagowi](https://github.com/ahmadexp)    | Initial Idea and Architecture

# License
Contributions to this Specification are made under the terms and conditions set forth in Open Web Foundation Contributor License Agreement (“OWF CLA 1.0”) (“Contribution License”) by: 
 
You can review the signed copies of the applicable Contributor License(s) for this Specification on the OCP website at http://www.opencompute.org/products/specsanddesign 
Usage of this Specification is governed by the terms and conditions set forth in Open Web Foundation Final Specification Agreement (“OWFa 1.0”) (“Specification License”).   
 
You can review the applicable Specification License(s) executed by the above referenced contributors to this Specification on the OCP website at http://www.opencompute.org/participate/legal-documents/
 Notes: 
 
1)     The following clarifications, which distinguish technology licensed in the Contribution License and/or Specification License from those technologies merely referenced (but not licensed), were accepted by the Incubation Committee of the OCP:  
 
None

 
NOTWITHSTANDING THE FOREGOING LICENSES, THIS SPECIFICATION IS PROVIDED BY OCP "AS IS" AND OCP EXPRESSLY DISCLAIMS ANY WARRANTIES (EXPRESS, IMPLIED, OR OTHERWISE), INCLUDING IMPLIED WARRANTIES OF MERCHANTABILITY, NON-INFRINGEMENT, FITNESS FOR A PARTICULAR PURPOSE, OR TITLE, RELATED TO THE SPECIFICATION. NOTICE IS HEREBY GIVEN, THAT OTHER RIGHTS NOT GRANTED AS SET FORTH ABOVE, INCLUDING WITHOUT LIMITATION, RIGHTS OF THIRD PARTIES WHO DID NOT EXECUTE THE ABOVE LICENSES, MAY BE IMPLICATED BY THE IMPLEMENTATION OF OR COMPLIANCE WITH THIS SPECIFICATION. OCP IS NOT RESPONSIBLE FOR IDENTIFYING RIGHTS FOR WHICH A LICENSE MAY BE REQUIRED IN ORDER TO IMPLEMENT THIS SPECIFICATION.  THE ENTIRE RISK AS TO IMPLEMENTING OR OTHERWISE USING THE SPECIFICATION IS ASSUMED BY YOU. IN NO EVENT WILL OCP BE LIABLE TO YOU FOR ANY MONETARY DAMAGES WITH RESPECT TO ANY CLAIMS RELATED TO, OR ARISING OUT OF YOUR USE OF THIS SPECIFICATION, INCLUDING BUT NOT LIMITED TO ANY LIABILITY FOR LOST PROFITS OR ANY CONSEQUENTIAL, INCIDENTAL, INDIRECT, SPECIAL OR PUNITIVE DAMAGES OF ANY CHARACTER FROM ANY CAUSES OF ACTION OF ANY KIND WITH RESPECT TO THIS SPECIFICATION, WHETHER BASED ON BREACH OF CONTRACT, TORT (INCLUDING NEGLIGENCE), OR OTHERWISE, AND EVEN IF OCP HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
