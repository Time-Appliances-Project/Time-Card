/* SPDX-License-Identifier: BSD-3-Clause */
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TimeSyncView: View {
    @EnvironmentObject private var monitor: TimeCardMonitor
    @EnvironmentObject private var timeSync: TimeSyncMonitor
    @EnvironmentObject private var deviceLab: DeviceLabMonitor
    @State private var port: TimeCardUARTPort = .gnss
    @State private var baud: UInt32 = 115_200
    @State private var sendPolls = true
    @State private var exportMessage = ""
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
        let assessment = timeSync.currentAssessment(at: TimeSyncMonotonic.now())
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ControlCenterPanel(title: "Time synchronization", subtitle: "Receiver time qualification and system-clock safety") {
                    Label("Observe only, system-clock steering is not enabled", systemImage: "lock.shield")
                        .font(.headline).foregroundStyle(.orange)
                    Text("Frequency lock, a plausible date, and valid UTC metadata are different things. This workspace checks receiver UTC, GPS, and leap-second evidence. It never treats UART arrival time as a precision timestamp or copies the Mac's clock back into a supposedly independent reference.")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 28) {
                        metric("PPS LOCK", monitor.snapshot?.clockInSync == true ? "In sync" : "Not confirmed")
                        metric("PHC UTC METADATA", monitor.snapshot?.utcOffsetValid == true ? "Valid bit set" : "Not valid")
                        metric("RECEIVER TIME", assessment.qualified ? "Consistent" : "Unqualified")
                        metric("SYNC CLOCK WRITES", "0")
                    }
                }
                ControlCenterPanel(title: "Live receiver session", subtitle: "Continuous, bounded-memory GNSS acquisition; reception freshness includes sleep") {
                    HStack {
                        Picker("Port", selection: $port) { Text("GNSS").tag(TimeCardUARTPort.gnss); Text("GNSS 2").tag(TimeCardUARTPort.gnss2) }
                            .frame(width: 180)
                        Picker("Host UART baud", selection: $baud) {
                            ForEach([9_600, 38_400, 57_600, 115_200, 230_400] as [UInt32], id: \.self) { Text(String($0)).tag($0) }
                        }.frame(width: 240)
                        Toggle("Read-only UBX polls", isOn: $sendPolls)
                    }.disabled(timeSync.running)
                    HStack {
                        Button("Start Session") { timeSync.start(port: port, baud: baud, poll: sendPolls) }
                            .buttonStyle(.borderedProminent)
                            .disabled(timeSync.running || timeSync.stopping || monitor.state != .connected || monitor.timeReferenceSessionInProgress || monitor.nativeSerialSessionInProgress)
                        Button(timeSync.stopping ? "Stopping…" : "Stop") { timeSync.stop() }.disabled(!timeSync.running || timeSync.stopping)
                        Spacer()
                        Text("RX \(timeSync.receivedBytes) B · TX polls \(timeSync.transmittedBytes) B · bad checksums \(timeSync.badFrames)")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    if monitor.nativeSerialSessionInProgress { Text("Disconnect the native serial session in UART and NMEA before starting receiver-time qualification.").foregroundStyle(.orange) }
                    Text(timeSync.message).textSelection(.enabled)
                    if timeSync.uartErrors > 0 {
                        Text("UART recovery events: \(timeSync.uartErrors). Lost bytes revoke time evidence; qualification requires fresh messages and a clean interval.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text("This session is shared with the GNSS page. Start changes only the host UART baud. Optional polls read identity, navigation, survey, RF and time metadata; they never persist receiver settings. Other hardware operations are blocked until Stop. Close external card-control clients. Sessions stop on card change or after 24 hours; only the latest 200 messages are retained.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ControlCenterPanel(title: "UTC and TAI evidence", subtitle: "Exact integer epochs, dynamic leap offset, no hard-coded current leap seconds") {
                    row("Receiver UTC solution", assessment.utc?.utcText ?? "Unavailable")
                    row("TAI-scale epoch", assessment.tai?.text ?? "Unavailable")
                    row("GPS minus UTC", assessment.gpsMinusUTC.map { "\($0) s" } ?? "Unavailable")
                    row("TAI minus UTC", assessment.taiMinusUTC.map { "\($0) s" } ?? "Unavailable")
                    row("Receiver-reported accuracy", assessment.accuracyNanoseconds.map { "\($0) ns, excludes UART latency" } ?? "Unavailable")
                    if assessment.qualified {
                        Text("These are receiver navigation-epoch values, not the current time extrapolated from packet arrival. Precision PHC association still requires a validated timing path.")
                            .foregroundStyle(.orange)
                    }
                    ForEach(assessment.reasons, id: \.self) { reason in Label(reason, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                }
                ControlCenterPanel(title: "System synchronization prerequisites", subtitle: "Every stage must qualify before a privileged clock writer can be enabled") {
                    row("Receiver reference", assessment.qualified ? "UTC/GPS/leap evidence agrees" : "Blocked: receiver reference unqualified")
                    row("PHC epoch and time scale", "Blocked: driver ABI v12 has no validated UTC/TAI provenance or GNSS epoch-association record")
                    row("SA53 PPS reference", deviceLab.atomic?.values["PpsInDetected"] == "1" ? "Detected in the last SA53 snapshot; not a fresh timing association" : "Not freshly confirmed; inspect Atomic Clock")
                    row("macOS clock ownership", timeSync.operatingSystemTimeService)
                    row("Privileged clock writer", "Not installed; no adjtime or settimeofday calls are made")
                    row("Tested controller policy", "Not connected to clocks: five stable samples, 100 ms maximum offset, 250 µs/s slew cap")
                    Button("Check macOS Time Service") { timeSync.refreshTimeServiceStatus() }
                    Text("The tested controller rejects stale samples, large phase discontinuities, duplicate samples, card changes and competing clock owners. Real system-clock discipline remains blocked until the PHC epoch is independently qualified and exclusive ownership is explicitly established. No automatic clock steps or network-time disabling are performed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ControlCenterPanel(title: "Receiver evidence log", subtitle: "Host receive times label observations, not GNSS epoch accuracy") {
                    HStack { Text("\(timeSync.events.count) retained messages; \(timeSync.discardedBytes) non-UBX/unsynchronized bytes").font(.caption); Spacer(); Button("Export Evidence…") { export() } }
                    if timeSync.events.isEmpty { Text("No complete UBX frames received.").foregroundStyle(.secondary) }
                    ForEach(timeSync.events.suffix(30).reversed()) { event in
                        HStack(alignment: .top) {
                            Image(systemName: event.checksumValid ? "checkmark.circle" : "xmark.circle").foregroundStyle(event.checksumValid ? .green : .orange)
                            Text(event.receivedAt, style: .time).font(.caption.monospaced()).frame(width: 90, alignment: .leading)
                            Text(event.message).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if !exportMessage.isEmpty { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
                }
            }.padding(24)
        }
        }
        .task { timeSync.refreshTimeServiceStatus() }
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.title3.monospacedDigit()) }
    }
    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) { Text(title).foregroundStyle(.secondary).frame(width: 210, alignment: .leading); Text(value).textSelection(.enabled); Spacer() }
    }
    private func export() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "timecard-time-evidence.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try timeSync.export(snapshot: monitor.snapshot).write(to: url, options: .atomic); exportMessage = "Saved " + url.lastPathComponent }
        catch { exportMessage = error.localizedDescription }
    }
}

struct LiveReceiverDashboard: View {
    @EnvironmentObject private var monitor: TimeCardMonitor
    @EnvironmentObject private var receiver: TimeSyncMonitor
    @State private var port: TimeCardUARTPort = .gnss
    @State private var baud: UInt32 = 115_200
    @State private var constellation = "All"
    @State private var exportMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ControlCenterPanel(title: "Live GNSS receiver", subtitle: "Direct receiver data, independent of FPGA summary-register availability") {
                HStack {
                    Picker("Port", selection: $port) { Text("GNSS").tag(TimeCardUARTPort.gnss); Text("GNSS 2").tag(TimeCardUARTPort.gnss2) }.frame(width: 180)
                    Picker("Baud", selection: $baud) {
                        ForEach([9_600, 38_400, 57_600, 115_200, 230_400] as [UInt32], id: \.self) { Text(String($0)).tag($0) }
                    }.frame(width: 175)
                    Spacer()
                }.disabled(receiver.running)
                HStack {
                    Button("Start Receiver") { receiver.start(port: port, baud: baud, poll: true) }
                        .buttonStyle(.borderedProminent).disabled(receiver.running || receiver.stopping || monitor.state != .connected)
                    Button(receiver.stopping ? "Stopping…" : "Stop") { receiver.stop() }.disabled(!receiver.running || receiver.stopping)
                    Spacer()
                    Text("RX \(receiver.receivedBytes) B · checksum errors \(receiver.badFrames) · UART recovery \(receiver.uartErrors)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text(receiver.running ? "Observing \(receiver.sessionPort.label) at \(receiver.sessionBaud) baud. Shared with Time Synchronization." : "Start to view satellites, survey-in, antenna health, and PPS metadata.")
                if !receiver.running { Text(receiver.message).font(.caption).foregroundStyle(.secondary) }
                Text("Read-only receiver queries. No survey restart, flash write, SA53 adjustment, or clock steering. Stop before using other hardware controls.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = TimeSyncMonotonic.now()
                let state = receiver.liveReceiver
                let pvt = state.frame(0x0107, at: now).flatMap { $0.payload.count == 92 ? $0 : nil }
                let sat = state.frame(0x0135, at: now).flatMap { frame -> TimeCardUBXFrame? in
                    let p = frame.payload
                    return p.count >= 8 && p[4] == 1 && p.count == 8 + Int(p[5]) * 12 ? frame : nil
                }
                let signals = sat?.navSatelliteSignals ?? []
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 18) {
                        ControlCenterPanel(title: "Navigation solution", subtitle: "Fresh NAV-PVT") {
                            if let pvt {
                                let p = pvt.payload
                                value("Fix", (p[21] & 1 != 0 ? "Valid " : "Invalid ") + fixName(p[20]))
                                value("Satellites used", "\(p[23])")
                                value("Time accuracy", "\(ReceiverWire.u32(p, 12)) ns (receiver estimate)")
                                value("Horizontal accuracy", String(format: "%.2f m", Double(ReceiverWire.u32(p, 40)) / 1_000))
                                DisclosureGroup("Position details") {
                                    value("Latitude / longitude", String(format: "%.7f°, %.7f°", Double(Int32(bitPattern: ReceiverWire.u32(p, 28))) / 10_000_000,
                                        Double(Int32(bitPattern: ReceiverWire.u32(p, 24))) / 10_000_000))
                                    value("Altitude above mean sea level", String(format: "%.3f m", Double(Int32(bitPattern: ReceiverWire.u32(p, 36))) / 1_000))
                                    value("Vertical accuracy", String(format: "%.2f m", Double(ReceiverWire.u32(p, 44)) / 1_000))
                                }.font(.caption)
                            } else { unavailable("Waiting for fresh NAV-PVT") }
                        }
                        ControlCenterPanel(title: "Receiver identity", subtitle: "MON-VER read-only query") {
                            if let identity = state.frame(0x0a04, at: now).flatMap(ReceiverIdentity.init) {
                                Text(identity.summary).font(.caption.monospaced()).textSelection(.enabled)
                            } else { unavailable("Waiting for receiver identity") }
                        }
                    }
                    survey(state, now)
                    sky(signals)
                    HStack(alignment: .top, spacing: 18) {
                        ControlCenterPanel(title: "Antenna and RF health", subtitle: "Fresh MON-RF, all reported RF blocks") {
                            if let frame = state.frame(0x0a38, at: now), let blocks = ReceiverRFBlock.decode(frame), !blocks.isEmpty {
                                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                                    value("RF \(block.id) antenna", block.antennaText + " · power " + block.powerText)
                                    value("Interference", block.jammingText + " · indicator \(block.indicator)/255")
                                }
                            } else { unavailable("Waiting for RF status") }
                        }
                        ControlCenterPanel(title: "PPS and time", subtitle: "Receiver metadata, not a PHC timing association") {
                            if let frame = state.frame(0x0d01, at: now), frame.payload.count == 16 {
                                let p = frame.payload
                                value("Time base", p[14] & 1 == 0 ? ([0: "GPS", 1: "GLONASS", 2: "BeiDou", 3: "Galileo", 4: "NavIC"][Int(p[15] & 15)] ?? "Unknown GNSS") : "UTC")
                                value("UTC available", p[14] & 2 != 0 ? "Yes" : "No")
                                value("Quantization error", p[14] & 16 == 0 ? "\(Int32(bitPattern: ReceiverWire.u32(p, 8))) ps" : "Invalid")
                            } else { unavailable("Waiting for TIM-TP") }
                            value("UTC/GPS/leap agreement", receiver.currentAssessment(at: now).qualified ? "Consistent" : "Unqualified")
                            Text("Receiver lock does not enable macOS clock synchronization.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
    private func sky(_ signals: [ReceiverSatelliteSignal]) -> some View {
        let options = ["All"] + Set(signals.map(\.constellation)).sorted()
        let filtered = constellation == "All" ? signals : signals.filter { $0.constellation == constellation }
        return ControlCenterPanel(title: "Satellite sky map", subtitle: "NAV-SAT azimuth, elevation, signal strength and use-in-fix flags") {
            HStack {
                Text("\(signals.count) tracked · \(signals.filter { $0.usedInFix == true }.count) used").font(.headline)
                Spacer()
                Picker("Constellation", selection: $constellation) { ForEach(options, id: \.self) { Text($0).tag($0) } }.frame(width: 215)
            }
            if signals.isEmpty { unavailable("No fresh satellite records. Stale markers are removed automatically.") }
            else {
                ReceiverSatelliteSkyMapView(signals: filtered)
                DisclosureGroup("Signal strengths by satellite") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(filtered) { signal in
                        HStack {
                            Text("\(signal.constellation) \(signal.satelliteID)").font(.caption.monospaced()).frame(width: 92, alignment: .leading)
                            ProgressView(value: Double(max(0, min(signal.cn0 ?? 0, 60))), total: 60)
                                .tint(signal.usedInFix == true ? .green : .cyan)
                            Text(signal.cn0Text).font(.caption.monospaced()).frame(width: 68)
                        }
                    }
                }
                }
                HStack {
                    Text("Green: used in fix. Cyan: tracked. Signal strength in dB-Hz.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Export Satellites…") { exportSatellites(signals) }
                }
            }
            if !exportMessage.isEmpty { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func survey(_ state: LiveReceiverState, _ now: Double) -> some View {
        let configuration = state.frame(0x068b, at: now).flatMap(ReceiverSurveyConfiguration.init)
        return ControlCenterPanel(title: "Survey-in", subtitle: "TIM-SVIN (F9T) or NAV-SVIN, with receiver configuration readback") {
            if let result = state.survey(at: now) {
                HStack {
                    Label(result.active ? "Survey in progress" : (result.valid ? "Survey position valid" : "Survey inactive / not valid"),
                          systemImage: result.valid ? "checkmark.seal.fill" : "scope")
                        .font(.headline).foregroundStyle(result.valid ? Color.green : Color.orange)
                    Spacer(); Text(result.source).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                value("Elapsed / observations", "\(result.duration) s · \(result.observations) observations")
                value("3D position estimate", String(format: "%.3f m", result.accuracyMeters))
                if let configuration {
                    value("Receiver mode", ["Disabled", "Survey-in", "Fixed position"][Int(configuration.mode)])
                    value("Required duration / accuracy", String(format: "%u s · %.3f m", configuration.minimumSeconds, configuration.accuracyLimitMeters))
                    if configuration.minimumSeconds > 0 {
                        ProgressView(value: min(Double(result.duration), Double(configuration.minimumSeconds)), total: Double(configuration.minimumSeconds))
                    }
                    if result.active && result.duration >= configuration.minimumSeconds {
                        Text("Minimum duration reached. Survey remains active until the receiver accepts the accuracy condition.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                } else { Text("Configured limits unavailable. No default duration or accuracy is assumed.").font(.caption).foregroundStyle(.secondary) }
                Text("Keep the antenna stationary. Completion is based on receiver flags, not elapsed time alone. Persistent survey and fixed-position changes are not enabled here.")
                    .font(.caption).foregroundStyle(.secondary)
            } else { unavailable("Waiting for fresh survey status. An inactive or unsupported receiver may not emit survey messages.") }
        }
    }
    private func value(_ title: String, _ text: String) -> some View {
        HStack(alignment: .top) { Text(title).foregroundStyle(.secondary); Spacer(); Text(text).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(.callout)
    }
    private func unavailable(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).font(.callout) }
    private func fixName(_ type: UInt8) -> String { [0: "no fix", 1: "dead reckoning", 2: "2D fix", 3: "3D fix", 4: "GNSS + dead reckoning", 5: "time-only fix"][Int(type)] ?? "unknown fix" }
    private func exportSatellites(_ signals: [ReceiverSatelliteSignal]) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "timecard-satellites.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let header = "constellation,satellite,cn0_dbhz,elevation_deg,azimuth_deg,used_in_fix\n"
        let rows = signals.map { signal -> String in
            let fields: [String] = [signal.constellation, signal.satelliteID,
                signal.cn0.map { String($0) } ?? "", signal.elevation.map { String($0) } ?? "",
                signal.azimuth.map { String($0) } ?? "", signal.usedInFix.map { String($0) } ?? ""]
            return fields.joined(separator: ",")
        }.joined(separator: "\n")
        do { try (header + rows + "\n").write(to: url, atomically: true, encoding: .utf8); exportMessage = "Saved \(url.lastPathComponent)" }
        catch { exportMessage = error.localizedDescription }
    }
}
