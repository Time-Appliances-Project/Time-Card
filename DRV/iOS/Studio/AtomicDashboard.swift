// SPDX-License-Identifier: BSD-3-Clause
import SwiftUI

struct InstrumentValue: View {
    let title: String
    let value: String
    var tint: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).eyebrow()
            Text(value).font(.system(.title3, design: .rounded, weight: .semibold))
                .foregroundStyle(tint).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

struct InstrumentTag: View {
    let title: String
    let tint: Color
    var body: some View {
        Text(title).font(.caption2.bold()).tracking(0.6).foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 6).background(tint.opacity(0.12), in: Capsule())
    }
}

struct AtomicDashboard: View {
    let clock: Oscillator
    @Environment(Monitor.self) private var model
    @State private var confirm = false
    private var demo: Bool { !model.connected }
    private var sample: AtomicReading? { demo ? .demo : model.atomic }
    private var canQuery: Bool {
        model.snapshot.direct && model.snapshot.sa53Enabled == true &&
        model.status == "Live" && !model.paused && !model.readingAtomic &&
        model.oscillator == .sa53 && model.device != nil
    }

    var body: some View {
        if clock == .mro50 {
            artPanel
        } else {
            sa53Panel
        }
    }

    private var artPanel: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let art = demo ? ARTReading.demo : model.artStatus
            let fresh = !model.paused && model.status == "Live" &&
                IMUReading.isRecent(received: model.receipt, now: .now, interval: model.interval)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("ART · mRO-50", systemImage: "atom").font(.headline)
                        Spacer()
                        InstrumentTag(title: demo ? "DEMO" : art == nil ? "FPGA" : fresh ? "LIVE" : "HISTORY",
                                      tint: fresh && art != nil ? .mintSignal : .amber)
                    }
                    if let art {
                        HStack {
                            InstrumentValue(title: "Rubidium lock", value: art.locked.map { $0 ? "Locked" : "Unlocked" } ?? "Unknown",
                                tint: (fresh || demo) && art.locked == true ? .mintSignal : .quiet)
                            InstrumentValue(title: "Oscillator", value: flag(art.enabled), tint: .aqua)
                        }
                        if let time = model.receipt, !demo {
                            Text("Received \(time.formatted(date: .abbreviated, time: .standard))")
                                .font(.caption.monospacedDigit()).foregroundStyle(Color.quiet)
                        }
                    } else {
                        Text(model.snapshot.artAvailable || model.source?.role == .secondary || model.clockOnly ? "Waiting for the ART FPGA to report oscillator status." :
                            "Update the Windows mobile helper to read the ART FPGA bridge.")
                            .font(.subheadline).foregroundStyle(Color.quiet)
                    }
                }.panel()
                ClockSchematic(clock: clock)
                if let art {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("FPGA readback").font(.headline)
                        HStack {
                            InstrumentValue(title: "Fine code", value: art.fine.map(String.init) ?? "N/A", tint: .aqua)
                            InstrumentValue(title: "Coarse code", value: art.coarse.map(String.init) ?? "N/A", tint: .lavender)
                        }
                        Divider()
                        LabeledContent("Temperature code", value: art.temperature.map(String.init) ?? "Unavailable")
                        LabeledContent("Serial route", value: flag(art.serialRoute))
                        LabeledContent("Phase meter", value: flag(art.phaseEnabled))
                        if let phase = art.phase { LabeledContent("Paired PPS phase", value: duration(phase)) }
                    }.font(.subheadline.monospacedDigit()).panel()
                }
                Text(demo ? "Simulated ART oscillator." : "Read-only ART bridge. This view does not send serial commands or adjust the clock.")
                    .font(.footnote).foregroundStyle(Color.quiet)
            }
        }
    }

    private func flag(_ value: Bool?) -> String {
        value.map { $0 ? "On" : "Off" } ?? "Unknown"
    }

    private var sa53Panel: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = Date()
            let date = model.atomicDate ?? now
            let reading = sample?.snapshot(at: date)
            let fresh = !demo && !model.paused && model.status == "Live" && model.atomicProblem == nil &&
                reading?.isFresh(at: now) == true
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label("MAC · SA53", systemImage: "atom").font(.headline)
                        Spacer()
                        InstrumentTag(title: demo ? "DEMO" : reading == nil ? "UART 2" : fresh ? "SNAPSHOT" : "HISTORY",
                                      tint: fresh ? .mintSignal : .amber)
                    }
                    if let reading {
                        lockPanel(reading, fresh: fresh || demo)
                        if !demo {
                            Text("Captured \(date.formatted(date: .abbreviated, time: .standard)) · SA5x")
                                .font(.caption).foregroundStyle(Color.quiet)
                        }
                    } else {
                        Text("Read the oscillator’s internal lock, PPS input, temperature, supply and alarms.")
                            .font(.subheadline).foregroundStyle(Color.quiet)
                    }
                    if demo {
                        Text("Simulated oscillator. Connect a Windows Time Card to read its SA53.")
                            .font(.footnote).foregroundStyle(Color.quiet)
                    } else if model.snapshot.sa53Enabled != true || !model.snapshot.direct {
                        Text("Connect to a Windows mobile host with the SA53 option enabled.")
                            .font(.footnote).foregroundStyle(Color.amber)
                    } else {
                        Button { confirm = true } label: {
                            HStack {
                                if model.readingAtomic { ProgressView() }
                                else { Image(systemName: "arrow.clockwise") }
                                Text(model.readingAtomic ? "Reading oscillator…" : "Read SA53")
                            }.frame(maxWidth: .infinity).padding(.vertical, 4)
                        }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink).disabled(!canQuery)
                        if let problem = model.atomicProblem {
                            Text(problem).font(.footnote).foregroundStyle(Color.amber)
                        }
                    }
                }.panel(Color(red: 0.08, green: 0.15, blue: 0.25))
                ClockSchematic(clock: clock)
                if let sample, let reading {
                    details(reading, issues: sample.issues)
                }
            }
        }
        .confirmationDialog("Read SA53 on UART 2?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Read once") { model.requestAtomic() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pause other serial readers first. This sets UART 2 to 57,600 baud, clears pending bytes and queries status. It does not tune the clock.")
        }
    }

    private func lockPanel(_ s: SA53Snapshot, fresh: Bool) -> some View {
        let locked = s.boolean("Locked")
        let pps = s.boolean("PpsInDetected")
        let tint: Color = !fresh || locked == nil ? .quiet : locked == true ? .mintSignal : .amber
        let progress = s.integer("LockProgress").flatMap { (0...100).contains($0) ? Int($0) : nil }
        return HStack(spacing: 20) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 8)
                if let progress {
                    Circle().trim(from: 0, to: CGFloat(progress)/100)
                        .stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                VStack(spacing: 3) {
                    Image(systemName: "atom").font(.title2)
                    Text(progress.map { "\($0)%" } ?? "N/A").font(.headline.monospacedDigit())
                }.foregroundStyle(tint)
            }.frame(width: 96, height: 96).padding(5).accessibilityElement(children: .combine)
                .accessibilityLabel("Lock progress").accessibilityValue(progress.map { "\($0)%" } ?? "Unknown")
            VStack(alignment: .leading, spacing: 12) {
                InstrumentValue(title: "Internal lock", value: locked.map { $0 ? "Locked" : "Acquiring" } ?? "Unknown", tint: tint)
                InstrumentValue(title: "PPS input", value: pps.map { $0 ? "Detected" : "Absent" } ?? "Unknown",
                                tint: fresh && pps == true ? .aqua : .quiet)
            }
        }
    }

    @ViewBuilder private func details(_ s: SA53Snapshot, issues: Int) -> some View {
        HStack {
            InstrumentValue(title: "Temperature", value: s.number("Temperature").map { String(format: "%.2f °C", $0 / 1000) } ?? "N/A")
            Divider()
            InstrumentValue(title: "Supply", value: s.number("PowerSupply").map { String(format: "%.3f V", $0 / 1000) } ?? "N/A")
        }.panel()
        VStack(alignment: .leading, spacing: 12) {
            Text("Discipline & phase").font(.headline)
            LabeledContent("Disciplining", value: state(s,"Disciplining"))
            LabeledContent("Discipline lock", value: s.boolean("DisciplineLocked").map { $0 ? "Locked" : "Unlocked" } ?? "Unknown")
            LabeledContent("Phase meter", value: state(s,"PhaseMetering"))
            LabeledContent("Jam sync", value: state(s,"JamSyncing"))
            Divider()
            LabeledContent("Diagnostic phase", value: s.phaseMeasurement.map { duration($0) } ?? "Withheld")
            Text(s.phaseQualification).font(.caption).foregroundStyle(Color.quiet)
        }.font(.subheadline).panel()
        VStack(alignment: .leading, spacing: 10) {
            Text("Health & runtime").font(.headline)
            Label(s.alarmDescription, systemImage: s.integer("Alarms") == 0 ? "checkmark.shield" : "exclamationmark.triangle")
                .foregroundStyle(s.integer("Alarms") == 0 ? Color.mintSignal : Color.amber)
            ForEach(["TotalRuntime","TotalLocktime"], id: \.self) { key in
                if let seconds = s.integer(key), seconds >= 0 {
                    LabeledContent(key == "TotalRuntime" ? "Runtime" : "Time locked",
                                   value: "\(seconds/86400) d \(seconds/3600%24) h \(seconds/60%60) min")
                }
            }
            if issues > 0 {
                Text(issues == 1 ? "One reply could not be verified. Affected fields are omitted." :
                    "\(issues) replies could not be verified. Affected fields are omitted.")
                    .font(.caption).foregroundStyle(Color.amber)
            }
        }.font(.subheadline).panel()
    }

    private func state(_ s: SA53Snapshot, _ key: String) -> String {
        flag(s.boolean(key))
    }
}

private struct ClockSchematic: View {
    let clock: Oscillator
    @State private var expanded = false
    private var title: String { clock.rawValue + " control loop" }
    private var explanation: String {
        clock == .mro50
            ? "The crystal drives a microwave synthesizer. Light through the rubidium cell feeds a detector, and the servo corrects the crystal frequency. The ART FPGA supplies the fine and coarse adjustment codes. Output alone does not prove lock."
            : "A modulated laser probes the rubidium vapor. A photodiode feeds the servo that steers the crystal. The clock divides 10 MHz to produce 1 PPS. Internal lock and external PPS discipline are separate."
    }
    private static let drawings: [Oscillator: UIImage] = {
        var images: [Oscillator: UIImage] = [:]
        for clock in Oscillator.allCases {
            let name = clock == .mro50 ? "Mro50Loop" : "Sa53Loop"
            if let path = Bundle.main.path(forResource: name, ofType: "png") {
                images[clock] = UIImage(contentsOfFile: path)
            }
        }
        return images
    }()
    @ViewBuilder private var image: some View {
        if let drawing = Self.drawings[clock] {
            Image(uiImage: drawing).resizable().interpolation(.high).scaledToFit()
                .accessibilityLabel(title).accessibilityHint(explanation)
        } else {
            Text(explanation).font(.footnote)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { expanded = true } label: {
                VStack(spacing: 8) {
                    HStack {
                        Text(title.uppercased()).eyebrow()
                        Spacer()
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    image
                }
            }.accessibilityLabel("Enlarge " + title)
            DisclosureGroup("How it works") {
                Text(explanation).foregroundStyle(Color.quiet).padding(.top, 6)
            }.font(.footnote)
        }.panel()
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                GeometryReader { proxy in
                    let width = max(proxy.size.width, min(proxy.size.height * 960 / 310, 1080))
                    ScrollView(.horizontal) {
                        image.frame(width: width, height: proxy.size.height)
                    }
                }
                .background(Color.ink).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { expanded = false } }
            }.preferredColorScheme(.dark)
        }
    }
}
