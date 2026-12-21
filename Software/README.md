# Time Card host software

For the [desktop development build](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/Software/TimingStudio/native/README.md),
start **Timing workspace** inside Time Card Studio on macOS or Windows. Use
**Designer** offline or connect **Timing host** to a Linux computer over SSH.

- The [timing experiments guide](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/Software/TimingStudio/README.md) covers PTP roles,
  PHC comparisons, servo plots, signal processing and logging.
- The [measurement guide](https://github.com/Time-Appliances-Project/Time-Card/blob/studio/timing-workbench/Software/TimingStudio/MEASUREMENTS.md) explains how to
  interpret phase traces, packet timing, wander statistics and reports.
- [`oscillatord`](oscillatord) disciplines an Orolia/Safran ART mRO-50 against
  its GNSS reference, initializes the card PHC, exports GNSS PPS to NTP shared
  memory, and provides monitoring telemetry.

The Linux kernel interface remains in [`../DRV/Linux`](../DRV/Linux). The
Windows driver and Time Card Studio sources are in
[`../DRV/Windows`](../DRV/Windows). Windows uses the vendored miniCOD source
directly for native ART mRO-50 discipline. The same
workspace can also connect to an `oscillatord` monitoring endpoint on a Linux
Time Card host. SA53 and other board variants are selected independently by
the Windows driver's oscillator-capability discovery.
