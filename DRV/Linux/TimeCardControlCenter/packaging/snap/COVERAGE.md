# Linux and Windows feature coverage

This comparison covers Linux development build 0.5.0. Check the installed version before following the [Snap guide](README.md).
The desktop includes local tools, remote connections and an embedded timing workspace.
The Linux driver and the permissions of the account running each tool determine which operations are available.

| Windows workspace | Linux implementation | Remaining work or validation |
| --- | --- | --- |
| Dashboard and subsystem map | GTK overview, selectable devices, rolling timing plots, live subsystem buttons, reports and session log | Test PCIe hot-plug, physical card layouts and extended diagnostics |
| Precision clock and calibration | Local PHC sampling, raw-clock drift, imported fits, Windows WiWi GNSS bridge and Linux timing jobs | Validate card PTM, GNSS reference and steering with a hardware timing host |
| SMA, generators, frequency and FPGA | Reviewed driver attributes, output phase and polarity, repeat count, gate interval, PPS and selected ToD, NMEA, IRIG and DCF fields | Hardware pulse tests, optional core contracts, exact start and remaining FPGA controls |
| GNSS and serial | gpsd, UBX sky map, fix, time, survey and leap data, checked NMEA, UART1 message rates, navigation rate, capture and replay | Physical serial access, constellation, RF, time pulse and position configuration, alternate line formats |
| Atomic clocks | SA.53 and mRO-50 diagrams with oscillatord status, tagged SA.53 queries and selected PPS, loop, tuning and metering controls | Physical UART validation, direct mRO-50 bridge control, SA.53 discipline, jam and persistence operations |
| Sensors and I2C | 3D card, IIO tilt, kernel device inventory, hwmon channels and multicolor LED controls | Fused IMU, low-level I2C and mux operations, LED electrical tests. Automatic indicator policy depends on the Linux driver |
| Profiles and support | Versioned JSON settings, individual reviewed changes, self-test and ZIP report | Windows XML interoperability, transactional restore and full hardware self-test |
| Telemetry | Sensor and frequency traces, timing histograms, zoom, freeze, hover and CSV or JSON export | Vibration and satellite history, longer recording sessions |
| Firmware | OCPC header, PCI ID, size and CRC validation | Flash programming and post-write verification |
| PTP, servo lab, designer and measurements | Embedded timing workspace, LinuxPTP jobs and analysis tools | Physical network timing, privileged steering and optional private components |
| TGPIO and NIC PPS | PHC input capture, period, phase, width and signed interval analysis | Physical pins, pin routing, suspend and resume, driver-specific calibration |
| Platform setup | Access diagnostics, terminal interface, themes, demo and SSH | Separate Linux kernel setup. No Windows broker or Device Manager. Time Stick firmware integration remains unavailable |

## Test boundaries

The validation host has two NIC PHCs, no PCIe Time Card, no IIO sensor
and no programmable PPS channels. A virtual Ethernet pair can test PTP
messages without steering a live clock. Pseudoterminals and simulated sysfs
can test protocol handling and settings review. Neither can establish
physical PPS accuracy, electrical behavior, lock, drift against GNSS or
firmware recovery. These remain release checks on suitable hardware.
