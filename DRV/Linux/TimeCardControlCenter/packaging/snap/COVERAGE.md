# Linux and Windows feature coverage

These notes apply to the Linux 0.6.0 development build. The [Snap guide](README.md) describes device access. A feature can be implemented in Studio and still require a specific driver, interface or host permission.

| Workspace | Linux implementation | Boundaries and hardware checks |
| --- | --- | --- |
| Dashboard and diagnostics | Device selection, live subsystem map, plots, self-test, session log and diagnostic ZIP | Check physical card discovery, hot-plug and vendor-specific FPGA cores |
| Precision clock | PHC samples, raw-clock drift, Windows WiWi GNSS bridge, imported calibration fits, bounded one-shot alignment and continuous discipline | Verify PTM, GNSS traceability and actual clock adjustments on a dedicated host |
| SMA, generators and timecodes | Reviewed routing, phase, polarity, repetition, gate interval, PPS, ToD, NMEA, DCF and additional IRIG modes | Only attributes exported by the driver are offered. PHC scheduling is separate from FPGA generators |
| GNSS and UART | gpsd, sky map, UBX navigation, RF and antenna reports, survey, fixed coordinates, time pulse, constellations, NMEA, message rates, line settings, recording and replay | Check receiver model, supported keys, time pulse output and persistent storage |
| Atomic clocks | SA.53 and mRO-50 diagrams, oscillatord status, SA.53 tagged commands, disciplining, jam and save, ART bridge reads, fine and coarse tuning, coarse save and EEPROM export | Test the UART and ART ioctl ABI on hardware. Driver acceptance cannot establish persistence after a power cycle |
| Sensors | 3D card, IIO gravity and fused quaternion sources, WiWi orientation, BNO08x capture and replay, vibration and motion export | Requires a supported sensor, mounting and mux path. Check orientation against a physical card |
| I2C and LEDs | Kernel child bus selection, bounded EEPROM or register reads, RGB cycle with restoration and driver-reported fault flags | No arbitrary raw writes. GNSS and SMA automation uses the separate [Linux LED policy](../../../R4006/README.md#led-policy) |
| Profiles | Versioned Linux JSON, Windows XML clock source export and selected clock and NMEA imports, reviewed changes with readback and guarded rollback | Windows FPGA identity and unportable routes are excluded. Review skipped fields. Recheck hardware after interrupted writes |
| Telemetry | Satellite, vibration, frequency and sensor plots, histograms, zoom, freeze, hover, CSV, JSON and continuous JSONL | Independently validate sensor units and long-duration capture |
| Firmware | OCPC header, PCI ID, bounds, CRC, SHA-256, simulated erase and verify, staged host programming through ptp_ocp and full payload comparison | Requires supported card, host access to devlink and read access to the matching MTD. No physical flash validation or automatic recovery |
| PTP and measurements | Designer, LinuxPTP, servo comparison, analysis, time transfer, logging and isolated PTP tests | Accuracy and steering require a physical network. Optional PTPBox console and research servos need a separately supplied bundle |
| TGPIO and NIC PPS | PHC capture, periodic output with phase or absolute start, pulse width and signed interval analysis | Requires a configured PHC channel. Check physical pins, polarity, suspend and resume on a supported host |
| Time Stick | Dedicated USB MIDI workspace, PTP roles, servo, GNSS, PPS, runs, firmware, simulation and TimeNIC | Check device permissions and optional services. Physical device update and recovery need validation. |
| Platform setup | Access diagnostics, themes, terminal, desktop simulation and SSH | Linux uses kernel modules and device permissions. Windows driver installation and broker operations are platform-specific |

## Interpreting the tests

A two-NIC test host can measure both PHCs relative to its raw monotonic clock.
This does not establish GNSS accuracy. A virtual network exercises PTP messages
without changing any live clock. Pseudoterminals, simulated sysfs, mock ioctls
and memory-backed flash exercise protocols and error handling. They cannot
verify electrical timing, actual GNSS lock or firmware recovery.
