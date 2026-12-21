/* SPDX-License-Identifier: BSD-3-Clause */
import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

private let dynamicsAmber = Color(red: 1, green: 2.0 / 3, blue: 0)

struct ClockDynamicsView: View {
    @EnvironmentObject private var monitor: TimeCardMonitor
    @EnvironmentObject private var remote: RemoteCardMonitor
    @State private var capture = ClockDynamicsCapture()
    @State private var imported: PhaseRecord?
    @State private var importGeneration = UUID()
    @State private var report: DynamicsReport?
    @State private var message = ""
    @State private var projection3D = true
    @State private var analyzedObservations: [DynamicsClockObservation] = []
    @State private var analyzedEvents: [DynamicsEvent] = []
    @State private var analyzedImport: PhaseRecord?
    @State private var analyzedSource = ""
    @State private var analyzedReference = ""
    @State private var analyzedIdentity: String?
    @State private var analyzedClockSource: String?
    private var source: String {
        if let imported {
            return imported.origin == .syntheticVerification ? "SYNTHETIC · " + imported.label : "IMPORTED · " + imported.label
        }
        return remote.selected ? "HOST-POLLED · \(remote.endpoint?.host ?? remote.host)" : "HOST-POLLED · This Mac"
    }
    private var reference: String {
        imported?.reference ?? "PHC minus the host system clock, relative to the first sample of this window. Epoch unqualified. Includes both clocks' behavior."
    }
    private var fresh: Bool {
        guard imported == nil, capture.blockedReason.isEmpty else { return false }
        if remote.selected { return remote.cardReady && remote.isFresh() }
        guard monitor.state == .connected, let updated = monitor.lastUpdated else { return false }
        return (0...6).contains(Date().timeIntervalSince(updated))
    }
    private var points: [DynamicsPoint] {
        imported?.observations.map { .init(time: $0.elapsedSeconds, phase: $0.phaseNanoseconds) } ?? capture.points
    }
    private var analysisKey: String { "\(capture.revision)-\(importGeneration)" }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("System Dynamics").font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        Text("Delay reconstruction · recurrence · fractal diagnostics").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(imported != nil ? "RECORDED" : fresh ? "LIVE" : "PAUSED / UNAVAILABLE")
                        .font(.caption.bold()).padding(8).background(.quaternary, in: Capsule())
                        .foregroundStyle(imported?.origin == .syntheticVerification ? .orange : fresh ? .green : .secondary)
                }
                HStack {
                    Button("Live Card") { imported = nil; importGeneration = UUID(); capture.reset(); report = nil; ingest() }
                    Button("Import Phase Record…") { importRecord() }
                    Button("Export Analysis…") { export() }.disabled(report == nil)
                    Spacer()
                    Text("Read-only · no clock writes").font(.caption).foregroundStyle(.secondary)
                }
                Text(source).font(.caption.weight(.semibold)).foregroundStyle(.blue)
                Text(reference).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
                if imported == nil && !capture.blockedReason.isEmpty {
                    Label(capture.blockedReason, systemImage: "pause.circle").font(.callout).foregroundStyle(.orange)
                }
                if let report {
                    summary(report)
                    if !report.reason.isEmpty {
                        Label(report.reason, systemImage: "hourglass").font(.callout).foregroundStyle(.orange)
                    }
                    if !report.stationarityWarning.isEmpty {
                        Label(report.stationarityWarning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    }
                    if report.available {
                        HStack(alignment: .top, spacing: 16) {
                            reconstruction(report)
                            recurrence(report)
                        }
                        evidence(report)
                    } else {
                        ControlCenterPanel(title: "Raw observations", subtitle: "No reconstructed states are substituted while evidence is insufficient") {
                            Chart(report.points) { point in
                                PointMark(x: .value("Elapsed (s)", point.time), y: .value("Phase (ns)", point.phase))
                                    .foregroundStyle(fresh || imported != nil ? dynamicsAmber : .gray).symbolSize(12)
                            }.chartYScale(domain: .automatic(includesZero: false)).frame(height: 150)
                        }
                    }
                    DisclosureGroup("Method and interpretation") {
                        Text(report.method).font(.caption).textSelection(.enabled)
                        Text("A three-coordinate picture is not an embedding-sufficiency claim. FNN, recurrence determinism and a noninteger graph dimension do not prove an attractor or chaos. No Lyapunov exponent, DMD controller margin or causal mechanism is inferred.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Live cadence uses the hardware host's monotonic acquisition times, not network receipt intervals. This remains host-polled data, not uniform hardware-timestamped stability metrology.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else { ProgressView("Waiting for analysis input…").padding(25) }
                if imported == nil && !capture.events.isEmpty {
                    DisclosureGroup("Acquisition boundaries (\(capture.events.count))") {
                        ForEach(capture.events.reversed()) { event in
                            Text(event.received.formatted(date: .omitted, time: .standard) + " · " + event.message)
                                .font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .onChange(of: remote.lastUpdated, initial: true) { _, _ in if remote.selected { ingest() } }
        .onChange(of: monitor.lastUpdated, initial: true) { _, _ in if !remote.selected { ingest() } }
        .onChange(of: remote.connected) { _, connected in
            if remote.selected && !connected && imported == nil { capture.interrupt("Remote connection stopped. Retained results are historical.", at: Date()) }
        }
        .onChange(of: monitor.state) { _, state in
            if !remote.selected && state != .connected && imported == nil { capture.interrupt("Local hardware unavailable. Retained results are historical.", at: Date()) }
        }
        .onChange(of: remote.selected) { _, _ in if imported == nil { capture.reset(); report = nil; ingest() } }
        .task(id: analysisKey) {
            let input = points
            let observations = imported == nil ? capture.observations : []
            let events = imported == nil ? capture.events : []
            let record = imported, label = source, explanation = reference
            let identity = imported == nil ? capture.identity : nil, readback = imported == nil ? capture.sourceKey : nil
            let computed = await Task.detached(priority: .utility) { NonlinearDynamics.analyze(input) }.value
            guard !Task.isCancelled else { return }
            report = computed
            analyzedObservations = observations; analyzedEvents = events; analyzedImport = record
            analyzedSource = label; analyzedReference = explanation
            analyzedIdentity = identity; analyzedClockSource = readback
        }
    }

    private func ingest() {
        guard imported == nil else { return }
        if remote.selected {
            let s = remote.snapshot
            capture.ingest(cross: remote.cardReady ? remote.timeFlowCrossTimestamp : nil,
                hostUptime: s["sample_uptime_ns"].string.flatMap(UInt64.init),
                identity: remote.cardReady ? (remote.endpoint?.host ?? remote.host) + "/" + (remote.selectedService ?? "") : nil,
                source: s["clock"]["name"].display + "/" + s["clock"]["active"].display + "/" + s["clock_sync"].display,
                received: remote.lastUpdated ?? Date())
        } else if let s = monitor.snapshot, monitor.state == .connected {
            capture.ingest(cross: .init(cardSeconds: s.cardSeconds, cardNanoseconds: s.cardNanoseconds,
                    systemBefore: s.systemTimeBeforeNanoseconds, systemAfter: s.systemTimeAfterNanoseconds),
                hostUptime: s.hostUptimeNanoseconds, identity: "local/\(s.service.id)",
                source: "\(s.clockSelect)/\(String(describing: s.clockInSync))", received: monitor.lastUpdated ?? Date())
        } else { capture.interrupt("No local Time Card clock samples are available.", at: Date()) }
    }
    private func summary(_ r: DynamicsReport) -> some View {
        HStack(spacing: 12) {
            metric("Window", "\(r.points.count) / 384", "64 samples unlock reconstruction")
            metric("Median cadence", r.summaryAvailable ? String(format: "%.3f s", r.medianInterval) : "Unavailable",
                   r.summaryAvailable ? String(format: "Max deviation %.2f%%", 100 * r.maximumCadenceDeviation) : "Waiting for paired samples")
            metric("Dynamic RMS", r.summaryAvailable ? String(format: "%.3f ns", r.dynamicRMS) : "Unavailable", "Mean removed, not timing accuracy")
            metric("Relative drift", r.summaryAvailable ? String(format: "%.3f ns/s", r.drift) : "Unavailable", "Includes reference and host behavior")
        }
    }
    private func metric(_ label: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.headline, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(.system(size: 10)).foregroundStyle(.secondary)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
    private func reconstruction(_ r: DynamicsReport) -> some View {
        ControlCenterPanel(title: "Delay-coordinate reconstruction", subtitle: "Standardized phase · raw samples, no detrending") {
            Toggle("3D projection, drag to rotate", isOn: $projection3D).toggleStyle(.checkbox)
            if projection3D {
                DelayOrbitView(states: r.states, historical: !fresh && imported == nil).frame(height: 225)
            } else {
                Chart(r.states) { point in
                    PointMark(x: .value("x(t), sigma", point.x), y: .value("x(t-lag), sigma", point.y))
                        .foregroundStyle(dynamicsAmber).symbolSize(12)
                }.chartXAxisLabel("x(t), sigma").chartYAxisLabel("x(t-lag), sigma").frame(height: 225)
            }
            Text("Lag \(r.delay) samples ≈ \(String(format: "%.3f", Double(r.delay) * r.medianInterval)) s · \(r.delayMethod)")
                .font(.caption).foregroundStyle(.secondary)
            Text(r.sufficientDimension.map { "FNN suggests dimension \($0) at the 5% threshold; not an attractor verdict." } ?? "Embedding dimension unresolved: no tested dimension meets the 5% FNN threshold.")
                .font(.caption).foregroundStyle(r.sufficientDimension == nil ? .orange : .secondary)
        }
    }
    private func recurrence(_ r: DynamicsReport) -> some View {
        ControlCenterPanel(title: "Recurrence quantification", subtitle: "Latest 128 delayed states · temporal neighbors excluded") {
            if let q = r.recurrence {
                RecurrenceMatrixView(matrix: q.matrix, historical: !fresh && imported == nil).frame(height: 248)
                HStack {
                    Text("RR " + percent(q.rate)); Spacer(); Text("DET " + percent(q.determinism)); Spacer(); Text("Lmax \(q.longestDiagonal)")
                }.font(.caption.monospaced())
                Text("Radius \(q.thresholdSigma, specifier: "%.1f")σ · Theiler \(q.theilerSamples) samples · \(q.eligiblePairs) eligible pairs. DET is a line statistic, not proof of deterministic dynamics.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func evidence(_ r: DynamicsReport) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ControlCenterPanel(title: "Embedding evidence", subtitle: "False nearest neighbors; ratios 10 and 2") {
                Chart(r.neighbors) { estimate in
                    if let fraction = estimate.fraction {
                        BarMark(x: .value("Dimension", estimate.dimension), y: .value("False neighbors (%)", fraction * 100)).foregroundStyle(.blue)
                    }
                    RuleMark(y: .value("5% threshold", 5)).lineStyle(StrokeStyle(dash: [3])).foregroundStyle(.secondary)
                }.frame(height: 120).chartYScale(domain: 0...100)
                Text(r.neighbors.map { "m\($0.dimension): \(percent($0.fraction)) (\($0.pairs) pairs)" }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ControlCenterPanel(title: "Higuchi graph dimension", subtitle: "Trace roughness, not an attractor dimension") {
                if let h = r.higuchi {
                    HStack {
                        Text(String(format: "Dₕ %.4f", h.dimension)).font(.title2.monospaced())
                        Spacer(); Text(String(format: "R² %.4f · kmax %d", h.rSquared, h.maximumInterval)).font(.caption)
                    }
                    Chart(h.curve) { point in
                        PointMark(x: .value("log(1/k)", point.x), y: .value("log length", point.y)).foregroundStyle(dynamicsAmber)
                    }.frame(height: 100).chartYScale(domain: .automatic(includesZero: false))
                    Text("Finite-record estimate. Drift, quantization, trends and sample count affect the result; a noninteger value does not establish chaos.")
                        .font(.caption).foregroundStyle(.secondary)
                } else { Text("Insufficient nonzero curve lengths for a fit.").foregroundStyle(.secondary) }
            }
        }
    }
    private func percent(_ x: Double?) -> String { x.map { String(format: "%.1f%%", 100 * $0) } ?? "Unavailable" }
    private func importRecord() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let metadata = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard metadata.isRegularFile == true, let size = metadata.fileSize, size <= PhaseRecord.maximumFileBytes else {
                throw MetrologyError.invalid("Choose a regular phase-record JSON file no larger than 8 MiB.")
            }
            let record = try PhaseRecord.decode(Data(contentsOf: url, options: .mappedIfSafe))
            imported = record; importGeneration = UUID(); report = nil
            message = "Imported provenance is retained. Sampling and reference declarations are not independently verified."
        } catch { message = error.localizedDescription }
    }
    private func export() {
        guard let report else { return }
        let record = DynamicsExport(exportedAt: Date(), source: analyzedSource, reference: analyzedReference,
            hardwareIdentity: analyzedIdentity, clockSourceReadback: analyzedClockSource, liveAtExport: fresh,
            rawClockObservations: analyzedObservations, events: analyzedEvents,
            importedRecord: analyzedImport, report: report)
        message = DeviceLabExport.json(record, name: "timecard-system-dynamics.json")
    }
}

private struct DelayOrbitView: View {
    let states: [DelayState]
    let historical: Bool
    @State private var yaw = 0.65
    @State private var pitch = -0.35
    @State private var dragStart: (Double, Double)?
    var body: some View {
        Canvas { context, size in
            let bound = max(1, states.flatMap { [abs($0.x),abs($0.y),abs($0.z)] }.max() ?? 1)
            let scale = min(size.width, size.height) * 0.30 / bound
            func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
                let a = x * cos(yaw) - z * sin(yaw), depth = x * sin(yaw) + z * cos(yaw)
                let b = y * cos(pitch) - depth * sin(pitch)
                return CGPoint(x: size.width / 2 + a * scale, y: size.height / 2 - b * scale)
            }
            for (label, x, y, z) in [("x(t)",bound,0.0,0.0),("x(t-τ)",0.0,bound,0.0),("x(t-2τ)",0.0,0.0,bound)] {
                var path = Path(); path.move(to: project(-x,-y,-z)); path.addLine(to: project(x,y,z))
                context.stroke(path, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3]))
                context.draw(Text(label).font(.system(size: 9)).foregroundColor(.secondary), at: project(x,y,z))
            }
            for i in states.indices {
                let p = states[i], here = project(p.x,p.y,p.z)
                let color = historical ? Color.gray : Color(red: Double(i) / Double(max(1,states.count - 1)), green: 0.65, blue: 1 - Double(i) / Double(max(1,states.count - 1)))
                if i > 0 {
                    let previous = states[i - 1]
                    var path = Path(); path.move(to: project(previous.x,previous.y,previous.z)); path.addLine(to: here)
                    context.stroke(path, with: .color(color.opacity(0.65)), lineWidth: 1)
                }
                context.fill(Path(ellipseIn: CGRect(x: here.x - 1.7, y: here.y - 1.7, width: 3.4, height: 3.4)), with: .color(color))
            }
        }
        .background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .gesture(DragGesture().onChanged { drag in
            if dragStart == nil { dragStart = (yaw,pitch) }
            yaw = (dragStart?.0 ?? yaw) + Double(drag.translation.width) * 0.01
            pitch = (dragStart?.1 ?? pitch) + Double(drag.translation.height) * 0.01
        }.onEnded { _ in dragStart = nil })
        .accessibilityLabel("Three-coordinate delay projection, \(states.count) measured states, standardized phase. Drag changes the camera only.")
    }
}
private struct RecurrenceMatrixView: View {
    let matrix: [String]
    let historical: Bool
    var body: some View {
        Canvas { context, size in
            let side = min(size.width,size.height), cell = side / Double(max(1,matrix.count))
            let left = (size.width - side) / 2
            for (i,row) in matrix.enumerated() { for (j,value) in row.utf8.enumerated() where value == 49 {
                context.fill(Path(CGRect(x: left + Double(j) * cell, y: Double(i) * cell, width: cell, height: cell)),
                             with: .color(historical ? .gray : dynamicsAmber))
            } }
        }.background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel("Recurrence matrix, \(matrix.count) by \(matrix.count), oldest states at top left. Temporal neighbors excluded.")
    }
}
