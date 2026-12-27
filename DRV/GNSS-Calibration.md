# GNSS clock calibration

Use the WiWi receiver as a frequency reference for clocks on the same Windows host. The host samples the clocks locally. The Mac receives results over SSH, so network latency does not enter the fit.

## Capture

1. Connect a GNSS antenna to WiWi. Confirm a valid 3D or time-only fix. Close other receiver readers and stop discipline before measuring. Leave timestamp channel GNSS1 idle. The receiver must already emit UBX NAV-PVT and TIM-TP at 1 Hz.
2. On Windows open **GNSS & ToD → Clock calibration**. In the desktop Mac app select **Remote Time Card**, set the Windows SSH host and path to the matching TimeCardRemoteBridge.exe build, then open **Time Synchronization → Compare clocks**. The Mac App Store build excludes SSH. A directly attached Mac card lacks this GNSS1 capture path.
3. Select the specific WiWi and, if available, the ADVA X1. The X1 needs a driver with hardware PTM support and a working PCIe route. The app does not install a test driver or substitute a software timestamp for missing PTM.
4. Choose 60, 120 or 300 seconds. Leave UART initialization off if the receiver is readable. If needed, the optional setting leaves the host UART at 115200 baud when the ToD parser matches. It sends no configuration to the receiver.
5. Start the measurement. On Mac review the host and card identities before confirming the temporary capture. A new control session uses the configured bridge and existing SSH permissions. Keep the app open until restoration is confirmed. Stop requests cancel the worker. After a connection loss check channel state on the host before retrying.
6. Choose a clock above the graph to inspect its phase. Export CSV for the phase history, fitted rates and elapsed-time conversion factors. No clock, oscillator, pin or PPS routing changes are applied.

## Read the results

Positive drift means the clock gains on GNSS. A clock at -2.23 ppm loses about 193 ms per day if its frequency stays constant. For offline calibration multiply elapsed intervals by the exported interval scale, equal to 1 / (1 + drift in ppm / 1,000,000). Never multiply absolute epochs. The correction column expresses the same factor in ppm relative to unity. It is not a servo command.

WiWi timestamps the pulses in hardware. The receiver status packets qualify the run but their arrival times never establish phase. Windows kernel clock brackets pair WiWi with Windows, the optional TGPIO CPU-derived counter and X1. Take the median of five offsets per card, then transfer the mean of the two flanking hardware PTM root-minus-X1 offsets. Interpolate clock differences at each pulse, subtract the initial offsets and fit phase against counted seconds. The direct X1-minus-root rate uses PTM alone. The plot starts at zero and cannot establish absolute UTC phase, oscillator provenance or physical pin accuracy.

## Quality checks

Missing events, discontinuities, a discipline lease or a driver failure interrupt measurement. GNSS qualification requires at least 31 matched edges, multiple fresh valid fixes spanning half the run, fix coverage with gaps up to 45 seconds and pulse-message coverage with gaps up to 20 seconds, including the boundaries. A reported invalid lock disqualifies the run. This is sampled evidence. Hardware capture loss and serial message loss are separate conditions. The PPS slave warning is displayed independently of GNSS1.

Corrections are withheld until capture restoration is verified. A trace also needs absolute drift below 1,000 ppm and less than 5 µs RMS residual. These are software screening thresholds, not a certified uncertainty budget. If a result is unqualified, check receiver configuration, competing UART readers and GNSS signal quality, then repeat.
