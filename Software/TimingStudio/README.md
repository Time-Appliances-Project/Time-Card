# Time Card Studio | Timing workspace

Open **Timing workspace** inside the macOS or Windows desktop preview. Studio runs the timing service and displays its eight tools in the app window. The native builds include the runtime. See the [desktop integration guide](native/README.md) for packaging and connection details.

Start in **Designer** with **Run** or **Step**, or open **Servo lab** to compare controllers. For hardware measurements, select **Timing host**, choose a trusted SSH destination and connect read only. Export recordings before switching sessions. Use **Stop jobs** before leaving a live experiment.

[Measurements](MEASUREMENTS.md) covers live and recorded phase, packet timing, signal inputs, wander, limits and PDF export.

## Optional standalone development mode

Use Python 3.11 or later and a current desktop browser. Chrome or Edge supports Web MIDI and continuous file recording. The designer, simulator and analyzer work without any devices.

```sh
python3 studio.py --offline --open
```

For a Linux host, use an existing SSH alias with a verified host key and key-based login. Use `--sudo` only for a trusted copy of this workspace when the remote account needs permission to read PHCs. It uses noninteractive sudo on the Linux host. This runs the host worker and attached clock and research modules with elevated privileges.

```sh
python3 studio.py --ssh timing-host --open
python3 studio.py --ssh timing-host --sudo --open
```

Select one command. The browser opens [the workspace](http://127.0.0.1:18420/). Keep the terminal open. An SSH worker reads commands over standard input and opens no network listener on the timing host. Studio binds to local ports 18420 and 18421. The second port serves the PTPBox console. Use `--port` to choose another adjacent pair.

**Stop acquisition before leaving.** Use **Clocks & ports > Stop all host jobs**, finish any disk recording, stop the Time Stick and disconnect it. Close the bridge with Ctrl+C. Closing a tab alone leaves host jobs running. The host worker exits on stream loss or a 25-second gap in bridge messages. External PTPBox agent tasks have their own lifecycle. A disconnected or suspended machine may need independent inspection.

## First experiment

1. In **Designer**, start the **Oscillator stability** example. The example uses synthetic samples. Click a block to see its values and parameters. Press **Run** to continue at a nominal 20 samples per second or use **Step**.
2. Drag blocks from the library. Click an output on the right and an input on the left, or pick the source in Inspector. Click a wire to disconnect it. Drag the background to pan, scroll to zoom and click **Fit** to recenter.
3. Connect a **Formula** block to two inputs. Try `sqrt(x^2+y^2)` or `sin(2*pi*t)*x+y`. The expression parser accepts scalar arithmetic, unary math functions and the variables `x`, `y` and `t`. It has no general code execution.
4. Open **Analyze**. Select overlays, freeze the trace or export a PNG. The tail selector sets the statistical window. Drag the plot to pan and double click to clear zoom. PNG saves the visible plot. Source CSV saves the complete retained source.
5. Use **Save** for a design and **Save all traces** for a recording. Editing a graph resets its signal state. Undo restores the prior design. Studio remembers one local draft, never hardware launches. Graph outputs are local data only. Direct cycles are rejected. Use **Servo lab** for feedback simulations.

## Measure real clocks

1. Open **Clocks & ports** and verify host, PHCs, NIC mapping, link state and active daemons.
2. Use **Plan all comparisons** on a host with up to six PHCs. This adds all NIC clock pairs and system comparisons. With two PHCs and the PTPBox reader it adds a second kernel-based comparison. Or choose **Compare**, configure a pair and click **Add to plan**.
3. **Review plan** shows normalized arguments and commands. A ticket expires after 90 seconds and can be used once. Click **Start instances** to measure. Positive offset means the target is ahead after subtracting the configured integer-second scale difference.
4. **Bracket** picks the shortest source-target-source measurement. **PTPBox** interpolates reference readings to the target instant in a common kernel clock domain. Precise timestamps are preferred, followed by extended cross timestamps with nine reads. The read span is a diagnostic, never an accuracy guarantee.
5. Use **Log** to send each incoming sample to Logbook, or **End log** to stop recording. Use **Inspect**, **Analyze** or **Design** on an instance. The last action loads a live monitor and processes the buffered recording, then follows new samples. To compare with another recording, load **Two-clock residual**, select the primary source above the canvas and configure **Trace tap**. This takes the last available second-source value no later than the primary timestamp, within the specified age. It does not resample or synchronize unrelated clocks.
6. Export results before closing the workspace. A host worker retains 6,000 rows per job and supplies up to 1,000 at a time. The browser retains up to 30,000 samples per live stream. A capture gap appears in the logbook if polling falls behind. Reconnect after a link failure and review ownership before any restart.

## Design and logging

The library includes 185 blocks. Use **Measurement** to read a numeric field such as `offset`, `phase`, `bracket`, `delay`, `freq`, `innovation` or `sigma`. Generator parameters use seconds, Hz, ns and ppb where indicated. Filters and statistics use sample windows. Timing deviations assume uniform input and phase in ns. Rolling statistics are descriptive and may overlap.

- **Triggered recorder** preserves a circular pre-trigger buffer, the rising event and post-trigger samples. Try the **Triggered capture** design. A retrigger starts a new capture.
- **CSV logger** and **JSONL logger** sample every N points. **Gated logger** requires a nonzero gate. **Event logger** records changes. **Interval logger** follows elapsed signal time. **Delta logger** records excursions from the last logged value.
- **Summary logger** emits count, mean, minimum, maximum, RMS and population standard deviation. **Alarm** emits entry and recovery events. **Logbook** adds manual markers, text and event filters, CSV and JSONL exports. The filter applies to all retained events. The table shows the last 250 matches.
- Up to 50,000 events remain in memory. **Record to disk** in Chrome or Edge streams new logbook events as JSONL regardless of display filters. Click **Finish recording** before closing. Only events wired to loggers, markers and host events are recorded. Browser background throttling, computer sleep and slow disks can lose data. Use dedicated acquisition for unattended or lossless work.
- **Analyzer > Import recording** accepts saved sessions, event JSONL and CSV with numeric fields. For external files use `t` in milliseconds or `time` in seconds. Without times it assumes one second per sample. Absolute hardware timestamps can be kept as strings to avoid precision loss. Import limit is 32 MB and 50,000 samples per trace.

## Servo lab and research

Compare PI, adaptive PI, LinReg, Kalman, adaptive Kalman, interacting multiple model (IMM), null frequency and an uncontrolled monitor. Each simulated oscillator sees the same noise realization, drift, phase disturbance and holdover interval. The correction freezes during holdover. Estimators reacquire on release. Truth is simulated phase without observation noise. No lab setting is applied to live hardware.

Choose a trace, histogram, empirical CDF, Hann-window amplitude spectrum, ADEV, MDEV, HDEV, TDEV or MTIE. Stability estimates use overlapping samples and powers of two. Time deviations use ns, frequency deviations use fractional frequency. Spectrum and stability plots reject sample spacing deviations over 10%. Missing points can affect estimates. Check cadence and gaps before interpreting results.

The optional PTPBox research panel supports stability reports, Bayesian change points, fractal analysis, entropy, offline PI optimization, ensemble weighting, dynamic modes, spectral cascade analysis, ARX identification and a stability atlas. Choose up to seven overlays. Reports use up to 512 recent phase samples, matched within a quarter interval. Save the report to retain the input and configuration.

## Hardware control

Read-only mode is the default for the Linux host. On a dedicated, prepared host with LinuxPTP and ethtool, enable hardware actions explicitly.

```sh
python3 studio.py --ssh timing-host --sudo --control --open
```

Use only on a trusted computer. The standalone development bridge is single-user and has no login. Desktop sessions require an app-issued session cookie. Keep it on loopback. Do not forward or publish its ports. Use a dedicated test network and confirm time scales, interface ownership, PHC selection, voltage and cabling before approving commands. The hardware switch applies only to Linux host jobs. The separate Time Stick SDK and external PTPBox agent control their own devices.

| Role | Behavior |
| --- | --- |
| Grandmaster | LinuxPTP server only, free running, clock class 248. Establish and verify the reference first. |
| Follower | LinuxPTP client only. Monitor avoids discipline. A live servo may slew its target. |
| Automatic and Boundary | LinuxPTP clock selection. Hardware boundary ports must share a PHC. |
| Discipline | Studio controller or native phc2sys PI or LinReg. Launch multiple instances with distinct destinations. |
| PPS input | Read external events with selectable supported edge and channel. Captures include device timestamps and phase. |
| PPS output | Configure a 1 Hz periodic output, phase and optional pulse width. Zero width requests the driver default. |

Studio enforces one clock writer, rejects clock cycles and conflicts over ports, pins and channels, and checks for other clock daemons. Check external ownership independently. A PHC may have an unreported user. Do not drive a pin already connected to another source. Nonprogrammable channels must be dedicated to this session.

Studio uses frequency steering on supported 64-bit Linux clocks and attempts to restore its initial frequency on normal stop. This cannot undo elapsed phase or guarantee rollback on a crash. Native daemons can leave frequency corrections and NIC timestamp settings behind. Hold, resume and live tuning are available for Studio discipline. Network instances support PMC readback. A launch plan is prevalidated, but startup failures can have partial effects. Confirm each state after starting or stopping.

## Time Stick and PTPBox

**Time Stick** uses the ISPCS V3 SDK on the Studio computer. Connect USB locally. The Mac preview uses CoreMIDI and Windows uses WebView2 MIDI permissions. In standalone mode, authorize MIDI SysEx in Chrome or Edge. Use a single owner at a time. Select follower, grandmaster or automatic mode, domain, rate and a supported servo. Host servos require explicit follower mode. The SDK governs feature eligibility. Use the PPS controls, CSV exports, run report, event stream or the integrated ISPCS dashboard.

**ISPCS firmware** checks the stable or beta catalog over HTTPS. A V3 catalog preview does not establish compatibility with an attached unit. Select **Connected stick** to check identity. Temporary RAM images require a verified RAM identity. Firmware downloads are rechecked against signed metadata, pinned public keys, package digest and payload before saving. This workspace does not flash the device. Use the ISPCS updater for installation and recovery.

Use `--observe` for an on-demand read-only PTPBox session on the Linux host. The observer opens available PHCs read-only, drops elevated privileges to the invoking SSH user before importing agent modules, and uses temporary storage. Requests and responses travel over a second SSH session without opening a remote listener. On normal exit the temporary files are removed. Only observation methods are exposed. BC1 and BC2 identify the first and second PHCs in device order. The labels and default topology in the console do not establish physical PTP roles. Use **Stream PHCs** to route the readings to Designer and Analyzer.

**PTPBox** includes the standalone console when prepared. Its appliance control functions require a separately configured PTPBox agent and any required access token. Use an existing trusted agent or SSH tunnel. Set `--agent http://127.0.0.1:8090` at launch. **Stream PHCs** reads the configured agent's `/api/phc` endpoint when read access is available without an interactive token. Console demos are separate from host data. Use **Clocks & ports > Compare > PTPBox** to measure two local PHCs over SSH without a full appliance. Never allocate your management NIC to a cascade.

## Build and verification

Core Python and browser code use standard libraries. Optional components stay outside version control. Use trusted, licensed source trees. Prepare the PTPBox standalone build and the ISPCS Time Stick developer web distribution with their own build procedures first.

```sh
python3 prepare.py --ptpbox /path/to/PTPBox --ispcs /path/to/ispcs
python3 -m unittest discover -s tests
node --test tests/*.test.mjs
```

With the bridge running on the default port, `node tests/firmware.mjs` checks the real ISPCS catalogs, verifies a package and tests corruption rejection without installing anything. The optional isolated LinuxPTP test script generates a shell test for a disposable network namespace without system time capability.

## Credits and distribution

Time Card Studio is part of the Time Appliances Project. Thanks to the ISPCS, Wi-Wi Stamp and OCP TAP communities. Optional integrations use the ISPCS Time Stick SDK, LinuxPTP, and Ahmad Byagowi's [PTPBox](https://github.com/ahmadexp/PTPBox) research and console. Upstream licenses apply independently. The private integration bundle is for local evaluation. Do not include private SDK components or the noncommercial PTPBox distribution in a public release without the appropriate rights.
