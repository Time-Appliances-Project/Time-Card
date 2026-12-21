/* SPDX-License-Identifier: BSD-3-Clause */
import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

struct PeripheralMetric: View {
    let title: String, value: String, detail: String
    var color: Color = .cyan
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(color)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(color.opacity(0.15)))
    }
}

struct SA53DiagnosticsView: View {
    let warnings: [String]
    var body: some View {
        let diagnostics = SA53TelemetryDiagnostics(warnings)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(diagnostics.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            if !diagnostics.optionalRejections.isEmpty {
                DisclosureGroup("Optional telemetry unavailable (\(diagnostics.optionalRejections.count))") {
                    Text("The oscillator rejected these optional queries. Values remain unavailable. This list is separate from oscillator alarms and does not establish clock health.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(diagnostics.optionalRejections.enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }.font(.callout)
            }
        }
    }
}

enum DeviceLabExport {
    @MainActor static func json<T: Encodable>(_ value: T, name: String) -> String {
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
            return try save(encoder.encode(value), name: name, type: .json)
        } catch { return "Export failed: " + error.localizedDescription }
    }
    @MainActor static func csv(_ value: String, name: String) -> String {
        do { return try save(Data(value.utf8), name: name, type: .commaSeparatedText) }
        catch { return "Export failed: " + error.localizedDescription }
    }
    @MainActor private static func save(_ data: Data, name: String, type: UTType) throws -> String {
        let panel = NSSavePanel(); panel.allowedContentTypes = [type]; panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return "" }
        try data.write(to: url, options: .atomic)
        return "Saved " + url.lastPathComponent
    }
}

/// A schematic is always available, even when the attached clock can't be queried.
/// All status values come from the same readback as the adjacent metrics.
struct ClockLoopDiagram: View {
    let art: Bool
    let status: String
    private var explanation: String {
        art
        ? "The crystal drives a microwave synthesizer. The servo looks for a dip in light passing through the rubidium cell and corrects the crystal frequency. The ART FPGA provides fine and coarse adjustment. The 10 MHz output can be present before lock."
        : "A modulated laser probes the rubidium vapor. The photodiode feeds the servo that steers the crystal. The clock divides its 10 MHz reference to produce 1 PPS. Internal lock and discipline to an external PPS are independent indications."
    }

    static func sa53(_ sample: SA53Snapshot?, historical: Bool = false) -> Self {
        guard let sample else { return .init(art: false, status: "Reference diagram · No clock reading") }
        let lock = sample.boolean("Locked").map { $0 ? "Locked" : "Acquiring" } ?? "Unknown"
        let pps = sample.boolean("PpsInDetected").map { $0 ? "Present" : "Absent" } ?? "Unknown"
        var discipline = "Unknown"
        if let enabled = sample.boolean("Disciplining") {
            discipline = enabled ? (sample.boolean("DisciplineLocked").map { $0 ? "Locked" : "Unlocked" } ?? "Enabled") : "Off"
        }
        let source = historical ? "Historical" : "Snapshot"
        return .init(art: false, status: "\(source)   ·   Rb \(lock)   ·   PPS input \(pps)   ·   Discipline \(discipline)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let artwork = NSImage(named: art ? "Mro50Loop" : "Sa53Loop") {
                Image(nsImage: artwork)
                    .resizable().interpolation(.high).aspectRatio(960.0/310.0, contentMode: .fit)
                    .accessibilityLabel(art ? "mRO-50 rubidium oscillator schematic" : "MAC-SA53 rubidium oscillator schematic")
                    .accessibilityHint(explanation)
            } else {
                Text(explanation).foregroundStyle(.white).padding()
            }
            DisclosureGroup {
                Text(explanation).font(.callout).foregroundStyle(.white.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(status).font(.callout.monospacedDigit()).fixedSize()
                        Spacer(minLength: 12)
                        Text("How it works").foregroundStyle(.cyan).fixedSize()
                    }
                    VStack(alignment: .leading) {
                        Text(status).font(.callout.monospacedDigit())
                        Text("How it works").foregroundStyle(.cyan)
                    }
                }
            }.padding(.horizontal, 18).padding(.vertical, 11)
                .foregroundStyle(.white).tint(.cyan)
                .background(Color.white.opacity(0.055))
        }
        .background(Color(red: 11/255, green: 23/255, blue: 41/255))
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.cyan.opacity(0.22)))
    }
}

struct AtomicClockView: View {
    @EnvironmentObject private var lab: DeviceLabMonitor
    @EnvironmentObject private var monitor: TimeCardMonitor
    @State private var parameter = "DigitalTuning"
    @State private var valueText = ""
    @AppStorage(SA53RefreshPolicy.preferenceKey) private var automatic = true
    @State private var now = Date()
    @State private var exportMessage = ""
    @State private var pending: Pending?
    private struct PollingIntent: Equatable {
        let enabled: Bool
        let reviewing: Bool
    }
    private enum Pending {
        case parameter(String, Int64, SA53Snapshot), action(SA53Client.Action, SA53Snapshot)
        var detail: String {
            switch self {
            case .parameter(let name, let value, let baseline): return "\(name): \(baseline.values[name] ?? "Unknown") → \(value)."
            case .action(let action, _): return action.rawValue + "."
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ControlCenterHeader()
                if monitor.snapshot?.boardProfile == 3 {
                    ClockLoopDiagram(art: true, status: "Reference diagram · Local ART telemetry unavailable")
                    Text("Use a Windows ART host in Remote Time Card for FPGA bridge readings.")
                        .foregroundStyle(.secondary)
                } else {
                    connectionPanel
                    if lab.supportsAtomic || monitor.snapshot == nil {
                        ClockLoopDiagram.sa53(lab.atomic, historical: lab.atomic?.isFresh(at: now) == false)
                    }
                }
                if let snapshot = lab.atomic, lab.supportsAtomic {
                    snapshotMetrics(snapshot)
                    identityPanel(snapshot)
                    phaseChart
                    steeringPanel(snapshot)
                    ControlCenterPanel(title: "Operating telemetry", subtitle: "Unavailable fields stay explicit when firmware does not implement them") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), alignment: .leading)], alignment: .leading, spacing: 14) {
                            ForEach(SA53Snapshot.telemetry, id: \.self) { key in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(key).font(.caption).foregroundStyle(.secondary)
                                    Text(snapshot.values[key] ?? "Unavailable").font(.callout.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                        SA53DiagnosticsView(warnings: snapshot.warnings)
                    }
                }
            }.padding(24)
        }
        .onChange(of: parameter) { _, _ in valueText = lab.atomic?.values[parameter] ?? "" }
        .onChange(of: lab.atomic?.capturedAt) { _, _ in if valueText.isEmpty { valueText = lab.atomic?.values[parameter] ?? "" } }
        .onChange(of: monitor.selectedServiceID) { _, _ in pending = nil; valueText = "" }
        .task(id: PollingIntent(enabled: automatic, reviewing: pending != nil)) {
            while !Task.isCancelled {
                now = Date()
                lab.pollAtomicIfNeeded(enabled: automatic, reviewing: pending != nil)
                do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            }
        }
        .confirmationDialog("Apply this SA53 operation?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            Button("Apply to SA53", role: .destructive) {
                if let pending {
                    switch pending {
                    case .parameter(let name, let value, let baseline): lab.setAtomic(name, value: value, baseline: baseline)
                    case .action(let action, let baseline): lab.atomicAction(action, baseline: baseline)
                    }
                }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text((pending?.detail ?? "") + " Timing outputs may change immediately. A fresh serial identity and safe mode combination are checked before sending. A timed-out write is never retried automatically; phase changes cannot be undone by a register rollback.")
        }
    }

    private var connectionPanel: some View {
        ControlCenterPanel(title: "SA53 atomic clock", subtitle: "Microchip MAC-SA5x · C3 protocol · MAC UART 2") {
            HStack(spacing: 18) {
                Image(systemName: "atom").font(.system(size: 48)).foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 5) {
                    Text(lab.atomic?.values["device?"] ?? "Identify the fitted oscillator").font(.title2.weight(.semibold))
                    Text("57,600 baud · checksummed, sequence-matched replies · serialized UART access")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if lab.atomicBusy { ProgressView().controlSize(.small) }
                Button("Refresh SA53", systemImage: "arrow.clockwise") { lab.refreshAtomic() }
                    .buttonStyle(.borderedProminent).disabled(!lab.supportsAtomic || lab.atomicBusy)
            }
            HStack {
                Toggle("Automatic SA53 refresh", isOn: $automatic).toggleStyle(.switch)
                    .help("Enabled by default while this page is open. Your preference is saved.")
                Spacer()
                Button("Export JSON…") {
                    if let snapshot = lab.atomic { exportMessage = DeviceLabExport.json(snapshot, name: "timecard-sa53.json") }
                }.disabled(lab.atomic == nil)
            }
            Text(lab.atomicMessage).font(.callout).textSelection(.enabled)
            Text(lab.atomicPollingMessage).font(.caption).foregroundStyle(.secondary)
            Text("Read-only queries on UART 2, five seconds between completed reads. Failures back off for 30 seconds. Receiver sessions and change reviews pause polling; no oscillator settings are changed automatically.")
                .font(.caption).foregroundStyle(.secondary)
            if let snapshot = lab.atomic {
                Label((snapshot.isFresh(at: now) ? "RECENT SNAPSHOT · " : "STALE SNAPSHOT · ") +
                      snapshot.capturedAt.formatted(date: .abbreviated, time: .standard),
                      systemImage: snapshot.isFresh(at: now) ? "clock.badge.checkmark" : "clock.badge.exclamationmark")
                    .font(.caption.bold()).foregroundStyle(snapshot.isFresh(at: now) ? Color.secondary : Color.orange)
                if !snapshot.isFresh(at: now) {
                    Text("Retained readings are historical, not current lock or alarm evidence. Refresh before relying on them.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if !lab.supportsAtomic {
                Text("Requires the Meta, Celestica or WiWi MAC UART and ABI v9 or newer. ART uses a different oscillator protocol and is not sent SA53 commands.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !exportMessage.isEmpty { Text(exportMessage).font(.caption) }
        }
    }

    private func snapshotMetrics(_ snapshot: SA53Snapshot) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190))], spacing: 14) {
            PeripheralMetric(title: "Physics lock", value: flag(snapshot, "Locked", yes: "Locked", no: "Acquiring"), detail: "Progress: " + formatted(snapshot, "LockProgress", unit: "%"), color: snapshot.isFresh(at: now) ? (snapshot.boolean("Locked") == true ? .green : .orange) : .secondary)
            PeripheralMetric(title: "PPS discipline", value: flag(snapshot, "DisciplineLocked", yes: "Locked", no: "Not locked"), detail: "Input: " + flag(snapshot, "PpsInDetected", yes: "Detected", no: "Absent"), color: snapshot.isFresh(at: now) ? (snapshot.boolean("DisciplineLocked") == true ? .green : .orange) : .secondary)
            PeripheralMetric(title: "Temperature", value: formatted(snapshot, "Temperature", divisor: 1000, unit: "°C"), detail: "SA53 ambient temperature", color: .pink)
            PeripheralMetric(title: "Supply", value: formatted(snapshot, "PowerSupply", divisor: 1000, unit: "V"), detail: "Oscillator input telemetry", color: .mint)
        }
    }

    private func identityPanel(_ snapshot: SA53Snapshot) -> some View {
        ControlCenterPanel(title: "Identity and alarms", subtitle: "Oscillator snapshot, not just PCI-card identity") {
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                ForEach(Array(SA53Snapshot.identity.dropFirst()), id: \.self) { key in
                    GridRow { Text(key).foregroundStyle(.secondary); Text(snapshot.values[key] ?? "Unavailable").textSelection(.enabled) }
                }
                GridRow {
                    Text("Active alarm mask").foregroundStyle(.secondary)
                    Text(snapshot.integer("Alarms").map { String(format: "0x%08llX", $0) } ?? "Unavailable")
                        .foregroundStyle(snapshot.isFresh(at: now) ? (snapshot.integer("Alarms") == 0 ? .green : .orange) : .secondary)
                }
            }.font(.callout.monospaced())
            Text(snapshot.alarmDescription).foregroundStyle(snapshot.isFresh(at: now) ? (snapshot.integer("Alarms") == 0 ? .green : .orange) : .secondary)
            Text("Alarm acknowledgement clears the alarm output latch, not the underlying condition.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func steeringPanel(_ snapshot: SA53Snapshot) -> some View {
        ControlCenterPanel(title: "Timing and steering controls", subtitle: "One reviewed parameter per operation, followed by readback") {
            HStack {
                Picker("Parameter", selection: $parameter) {
                    ForEach(SA53Parameter.writable) { Text($0.id).tag($0.id) }
                }.frame(maxWidth: 330)
                TextField("Integer value", text: $valueText).textFieldStyle(.roundedBorder).frame(width: 160)
                Text(definition.unit).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Review Change…") { review(snapshot) }
                    .disabled(snapshot.integer(parameter) == nil || Int64(valueText) == nil || controlsBlocked(snapshot))
            }
            Text("Current: \(snapshot.values[parameter] ?? "Unavailable") · Allowed: \(definition.range.lowerBound)...\(definition.range.upperBound), step \(definition.step)")
                .font(.caption.monospaced()).foregroundStyle(.secondary)
            Text("Disciplining and phase metering are mutually exclusive. Analog tuning requires zero digital tuning and disabled disciplining. Disable conflicting modes explicitly before enabling another mode. PPS width is limited to at least 100 ns in this UI.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(SA53Client.Action.allCases) { action in
                    Button(action.rawValue + "…") { pending = .action(action, snapshot) }
                        .disabled(controlsBlocked(snapshot))
                }
            }
            Text("Close other oscillator-control applications before applying. These controls affect the oscillator's 10 MHz and 1PPS outputs. JamSync and discipline activation can move PPS phase. Store writes oscillator flash; Load replaces volatile settings. PpsQErr is a transient correction, not a persistent readback setting. No CPU reset, calibration latch, or baud-change command is exposed. This does not set the Mac's clock or establish the card's UTC epoch.")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private var definition: SA53Parameter { SA53Parameter.writable.first { $0.id == parameter }! }
    private func review(_ snapshot: SA53Snapshot) {
        do {
            guard let value = Int64(valueText) else { return }
            try definition.validate(value)
            pending = .parameter(parameter, value, snapshot)
        } catch { exportMessage = error.localizedDescription }
    }
    private func flag(_ snapshot: SA53Snapshot, _ key: String, yes: String, no: String) -> String {
        snapshot.boolean(key).map { $0 ? yes : no } ?? "Unknown"
    }
    private func controlsBlocked(_ snapshot: SA53Snapshot) -> Bool {
        lab.atomicBusy || monitor.commandInProgress || monitor.timeReferenceSessionInProgress ||
            !snapshot.canReviewControls(at: now)
    }
    private func formatted(_ snapshot: SA53Snapshot, _ key: String, divisor: Double = 1, unit: String) -> String {
        snapshot.number(key).map { String(format: "%.2f %@", $0 / divisor, unit) } ?? "Unavailable"
    }
    private var phaseChart: some View {
        ControlCenterPanel(title: "PPS phase history", subtitle: "Oscillator phase meter, in nanoseconds; up to 120 refreshes retained") {
            if lab.atomicHistory.contains(where: { $0.phaseMeasurement != nil }) {
                Chart(Array(lab.atomicHistory.enumerated()), id: \.offset) { _, sample in
                    if let phase = sample.phaseMeasurement {
                        LineMark(x: .value("Time", sample.capturedAt), y: .value("Phase", phase)).foregroundStyle(.cyan)
                        PointMark(x: .value("Time", sample.capturedAt), y: .value("Phase", phase)).foregroundStyle(.cyan)
                    }
                }.chartYAxisLabel("ns").frame(height: 180)
            } else { Text("Phase history requires a detected PPS input and active disciplining or phase metering. An inactive raw Phase register is not plotted as zero.").foregroundStyle(.secondary).frame(height: 100) }
        }
    }
}
