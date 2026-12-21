/* SPDX-License-Identifier: BSD-3-Clause */
import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers


struct PrecisionObservatoryView: View {
    @EnvironmentObject private var monitor: TimeCardMonitor
    @EnvironmentObject private var lab: DeviceLabMonitor
    @ObservedObject var observatory: PrecisionObservatory
    @State private var showResidual = false
    @State private var pendingReplacement: Replacement?
    private enum Replacement: String, Identifiable {
        case capture, verification
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ControlCenterHeader()
                controls
                if let report = observatory.report {
                    summary(report)
                    phaseChart(report)
                    stabilityPanel(report)
                    thermalPanel(report)
                } else {
                    ContentUnavailableView("Build a phase record", systemImage: "waveform.path",
                        description: Text("Two valid observations unlock phase statistics. Uniform records unlock stability estimates. No simulated data is substituted for missing hardware."))
                        .frame(minHeight: 260)
                }
            }.padding(22)
        }
        .onReceive(lab.$atomic) { observatory.receive($0) }
        .onChange(of: monitor.selectedServiceID) { _, _ in observatory.stop("Capture stopped: selected Time Card changed.") }
        .onChange(of: monitor.timeReferenceSessionInProgress) { _, active in
            if active { observatory.stop("Capture stopped: GNSS reception now owns the card. The existing phase record is retained.") }
        }
        .onDisappear { observatory.stop("Capture stopped on leaving Precision Observatory. The record is retained.") }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                if observatory.capturing && !lab.atomicBusy && !monitor.timeReferenceSessionInProgress { lab.refreshAtomic() }
            }
        }
        .confirmationDialog("Replace the current phase record? Export it first if you want to keep it.",
            isPresented: Binding(get: { pendingReplacement != nil }, set: { if !$0 { pendingReplacement = nil } }),
            titleVisibility: .visible, presenting: pendingReplacement) { action in
            Button(action == .capture ? "Start new SA53 capture" : "Load synthetic verification", role: .destructive) { replace(action) }
        }
    }

    private var controls: some View {
        ControlCenterPanel(title: "Precision Observatory", subtitle: "Phase metrology · oscillator diagnostics · stability analysis") {
            HStack(spacing: 16) {
                Image(systemName: "waveform.path.ecg.rectangle").font(.system(size: 42)).foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 5) {
                    Text(observatory.record?.label ?? "Measure the clock, understand the noise").font(.title2.weight(.semibold))
                    Text(sourceLabel).font(.callout.weight(.medium)).foregroundStyle(sourceColor)
                }
                Spacer()
                if observatory.capturing {
                    Button("Stop Capture", systemImage: "stop.circle") { observatory.stop() }.buttonStyle(.borderedProminent)
                } else {
                    Button("New SA53 Capture", systemImage: "record.circle") { requestReplacement(.capture) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!lab.supportsAtomic || lab.atomicBusy || monitor.timeReferenceSessionInProgress || monitor.peripheralOperationInProgress)
                }
            }
            HStack {
                Button("Import Phase Record…", systemImage: "square.and.arrow.down") { importRecord() }.disabled(observatory.capturing)
                Button("Export Record…") {
                    if let record = observatory.report?.record { observatory.message = DeviceLabExport.json(record, name: "timecard-phase-record.json") }
                }.disabled(observatory.report == nil)
                Button("Export Analysis…") {
                    if let report = observatory.report { observatory.message = DeviceLabExport.json(report, name: "timecard-metrology-report.json") }
                }.disabled(observatory.report == nil)
                Spacer()
                Button("Verification Signal…") { requestReplacement(.verification) }.disabled(observatory.capturing)
            }
            Text(observatory.message).font(.callout).textSelection(.enabled)
            if let record = observatory.record {
                Text("\(record.observations.count) observations · " + record.capturedAt.formatted(date: .abbreviated, time: .standard))
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Reference and interpretation") {
                    Text(record.reference).font(.caption.monospaced()).textSelection(.enabled)
                    Text("These results do not establish traceable UTC, intrinsic free-running oscillator stability, or standards compliance. No PHC epoch, host-clock offset or clock-control commands are used.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sourceLabel: String {
        guard let record = observatory.record else { return "Read-only tools. Your clock settings stay unchanged." }
        switch record.origin {
        case .sa53HostPolled: return observatory.capturing ? "LIVE · HOST-POLLED DIAGNOSTICS" : "HISTORICAL · HOST-POLLED DIAGNOSTICS"
        case .uniformMeasurement: return "IMPORTED · DECLARED UNIFORM SAMPLING, NOT VERIFIED"
        case .syntheticVerification: return "SYNTHETIC VERIFICATION · NOT HARDWARE DATA"
        }
    }
    private var sourceColor: Color { observatory.record?.origin == .syntheticVerification ? .orange : .cyan }
    private func ns(_ value: Double) -> String { String(format: "%.3f ns", value) }

    private func summary(_ report: MetrologyReport) -> some View {
        let s = report.summary
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                PeripheralMetric(title: "Mean phase", value: ns(s.meanNanoseconds), detail: "Signed offset relative to the reference")
                PeripheralMetric(title: "Dynamic RMS", value: ns(s.dynamicRMSNanoseconds), detail: "Mean removed, population normalization", color: .mint)
                PeripheralMetric(title: "P95 absolute", value: ns(s.p95AbsoluteNanoseconds), detail: "Nearest-rank 95th percentile", color: .orange)
                PeripheralMetric(title: "Phase slope", value: String(format: "%.4f ns/s", s.slopeNanosecondsPerSecond), detail: "Linear residual trend, not a tuning command", color: .purple)
            }
            HStack {
                Text("RMS: \(ns(s.rmsNanoseconds))   •   Peak-to-peak: \(ns(s.peakToPeakNanoseconds))   •   Max |phase|: \(ns(s.maximumAbsoluteNanoseconds))")
                Spacer()
                Text(String(format: "Span %.1f s · spacing %.3f…%.3f s", s.durationSeconds, s.minimumSpacingSeconds, s.maximumSpacingSeconds))
            }.font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    private func phaseChart(_ report: MetrologyReport) -> some View {
        ControlCenterPanel(title: "Phase history", subtitle: "Nanoseconds relative to the declared reference, plotted at recorded elapsed times") {
            Text(sourceLabel).font(.caption.weight(.semibold)).foregroundStyle(sourceColor)
            Toggle("Remove linear trend for this chart only", isOn: $showResidual).toggleStyle(.checkbox)
            Chart(Array(report.record.observations.enumerated()), id: \.offset) { _, point in
                LineMark(x: .value("Elapsed seconds", point.elapsedSeconds), y: .value("Phase (ns)", chartPhase(point, report)))
                    .foregroundStyle(.cyan)
            }.chartXAxisLabel("Elapsed time (s)").chartYAxisLabel("Phase (ns)").frame(height: 230)
            Text("Detrended RMS: " + ns(report.summary.detrendedRMSNanoseconds) + ". Stability calculations always use the original, unfiltered phase data.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func chartPhase(_ point: PhaseObservation, _ report: MetrologyReport) -> Double {
        point.phaseNanoseconds - (showResidual ? report.summary.interceptNanoseconds + report.summary.slopeNanosecondsPerSecond * point.elapsedSeconds : 0)
    }

    private func stabilityPanel(_ report: MetrologyReport) -> some View {
        ControlCenterPanel(title: "Stability and time-interval error", subtitle: "NIST SP 1065 · overlapping estimators · powers-of-two averaging times") {
            Text(sourceLabel).font(.caption.weight(.semibold)).foregroundStyle(sourceColor)
            if report.record.sampleIntervalSeconds == nil {
                Label("Uniform sampling required", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
                Text("SA53 serial snapshots are sequential, host-polled observations, not a uniform phase stream. ADEV, MDEV, HDEV, TDEV, MTIE and TIE RMS are withheld. Import an uninterrupted uniformly sampled measurement record to calculate them.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if report.estimates.isEmpty {
                Text("More samples are needed. Every estimate requires at least three overlapping terms.")
            } else {
                HStack(alignment: .top, spacing: 22) {
                    stabilityChart(report.estimates.filter { $0.metric.frequency }, title: "Fractional frequency")
                    stabilityChart(report.estimates.filter { !$0.metric.frequency }, title: "Time error (ns)")
                }
                Text("Log scales show positive estimates only. Exact zeros remain in the table and exports. Term counts overlap and are not independent observations; confidence bounds and compliance masks are not inferred.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Numerical estimates and sample counts") {
                    Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 7) {
                        GridRow { Text("Metric"); Text("τ (s)"); Text("Estimate"); Text("Terms") }.fontWeight(.semibold)
                        ForEach(report.estimates) { estimate in
                            GridRow {
                                Text(estimate.metric.rawValue)
                                Text(String(format: "%.6g", estimate.tauSeconds))
                                Text(String(format: "%.6g", estimate.value) + (estimate.metric.frequency ? " fractional" : " ns"))
                                Text(String(estimate.termCount))
                            }
                        }
                    }.font(.caption.monospaced()).textSelection(.enabled).padding(.top, 8)
                }
            }
        }
    }

    private func stabilityChart(_ estimates: [StabilityEstimate], title: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            let positive = estimates.filter { $0.value > 0 }
            if positive.isEmpty {
                Text("No positive estimates to plot on a logarithmic scale.").foregroundStyle(.secondary).frame(height: 220)
            } else {
                Chart(positive) { value in
                    LineMark(x: .value("τ (s)", value.tauSeconds), y: .value(title, value.value))
                        .foregroundStyle(by: .value("Metric", value.metric.rawValue))
                        .symbol(by: .value("Metric", value.metric.rawValue))
                }.chartXScale(type: .log).chartYScale(type: .log).chartXAxisLabel("Averaging time τ (s)").frame(height: 220)
            }
        }.frame(maxWidth: .infinity)
    }

    private func thermalPanel(_ report: MetrologyReport) -> some View {
        ControlCenterPanel(title: "Thermal correlation", subtitle: "Exploratory phase-versus-temperature regression, not an automatic correction") {
            Text(sourceLabel).font(.caption.weight(.semibold)).foregroundStyle(sourceColor)
            if let thermal = report.summary.thermalCorrelation {
                HStack(spacing: 12) {
                    PeripheralMetric(title: "Phase / temperature", value: String(format: "%.3f ns/°C", thermal.phaseSlopeNanosecondsPerCelsius), detail: "Univariate least-squares slope", color: .pink)
                    PeripheralMetric(title: "Pearson r", value: String(format: "%.3f", thermal.pearsonR), detail: "\(thermal.pairedCount) paired observations", color: .purple)
                    PeripheralMetric(title: "Temperature span", value: String(format: "%.3f °C", thermal.temperatureSpanCelsius), detail: "Observed range, no extrapolation", color: .orange)
                }
                Text("Correlation can reflect common time drift, servo behavior or sequential-query delay. It does not establish causation or justify a compensation coefficient.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Waiting for at least 8 phase/temperature pairs, a temperature span of 0.1 °C, and nonzero phase variation. Missing temperatures are not filled in.").foregroundStyle(.secondary)
            }
        }
    }

    private func requestReplacement(_ action: Replacement) {
        if observatory.record != nil { pendingReplacement = action } else { replace(action) }
    }
    private func replace(_ action: Replacement) {
        if action == .capture, let serviceID = monitor.selectedServiceID {
            observatory.start(serviceID: serviceID); lab.refreshAtomic()
        } else if action == .verification {
            do { try observatory.load(.verification(), imported: false) }
            catch { observatory.message = error.localizedDescription }
        }
    }
    private func importRecord() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = "Import a Time Card phase-record JSON. Export the verification signal for a schema example. The file replaces the displayed record, not hardware settings."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            let data = try handle.read(upToCount: PhaseRecord.maximumFileBytes + 1) ?? Data()
            try observatory.load(PhaseRecord.decode(data), imported: true)
        } catch { observatory.message = "Import rejected; existing record retained. " + error.localizedDescription }
    }
}
