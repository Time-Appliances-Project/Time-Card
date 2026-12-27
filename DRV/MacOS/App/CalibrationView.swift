// SPDX-License-Identifier: BSD-3-Clause
import AppKit
import SwiftUI
import Charts
import UniformTypeIdentifiers

struct CalibrationView: View {
    let endpoint: RemoteEndpoint
    @Environment(\.dismiss) private var dismiss
    @State private var session: CalibrationSession?
    @State private var cards: [RemoteJSON] = []
    @State private var reference = ""
    @State private var target = "none"
    @State private var seconds = 120
    @State private var initialize = false
    @State private var working = false
    @State private var stopping = false
    @State private var review = ""
    @State private var showReview = false
    @State private var message = ""
    @State private var report: CalibrationReport?
    @State private var selected = ""
    private func ids(_ prefix: String) -> [RemoteJSON] {
        cards.filter { $0["accessible"].bool == true && $0["name"].display.hasPrefix(prefix) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Label("GNSS clock calibration", systemImage:"waveform.path.ecg").font(.title2.bold())
                    Text(endpoint.host + "  ·  " + endpoint.bridge).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("Done") { dismiss() }.disabled(working)
            }
            Text("Compare clocks on the Windows host against WiWi GNSS1 PPS. The bridge temporarily enables capture and reads the receiver. Clock settings stay unchanged.").foregroundStyle(.secondary)
            HStack {
                Picker("Reference",selection:$reference) {
                    Text("Select WiWi").tag("")
                    ForEach(ids("WiWi"),id:\.self) { Text($0["name"].display).tag($0["id"].display) }
                }
                Picker("PTM",selection:$target) {
                    Text("No target").tag("none")
                    ForEach(ids("ADVA Time Card X1"),id:\.self) { Text($0["name"].display).tag($0["id"].display) }
                }
                Picker("Run",selection:$seconds) { ForEach([60,120,300],id:\.self) { Text("\($0) s").tag($0) } }.frame(width:120)
            }.disabled(working)
            Toggle("Initialize host GNSS UART and leave it at 115200 baud",isOn:$initialize).disabled(working)
            HStack {
                Button("Review measurement") { Task { await prepare() } }.buttonStyle(.borderedProminent)
                    .disabled(working || reference.isEmpty)
                Button(stopping ? "Stopping…" : "Stop") { stopping=true }.disabled(!working || stopping)
                Spacer()
                Button("Export CSV…") { save() }.disabled(report?.Finished != true || working)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange).textSelection(.enabled) }
            if let report { CalibrationResults(r:report,selected:$selected) }
            else {
                Spacer()
                ContentUnavailableView("Waiting for a capture",systemImage:"clock.badge.checkmark",
                  description:Text("Choose a WiWi reference and optionally an X1. Review opens a separate control connection to this bridge."))
                Spacer()
            }
        }
        .padding(24).frame(width:820,height:730)
        .interactiveDismissDisabled(working)
        .task { await connect() }
        .onDisappear { let old=session; Task { await old?.close() } }
        .alert("Start calibration?",isPresented:$showReview) {
            Button("Cancel",role:.cancel) { working=false }
            Button("Measure") { Task { await run() } }
        } message: { Text(review) }
    }
    private func connect() async {
        do {
            let link = try CalibrationSession(endpoint:endpoint)
            session=link; cards=try await link.cards()
            if ids("WiWi").count==1 { reference=ids("WiWi")[0]["id"].display }
            if ids("ADVA Time Card X1").count==1 { target=ids("ADVA Time Card X1")[0]["id"].display }
            if ids("WiWi").isEmpty { message="No accessible WiWi card on this host." }
        } catch { message=error.localizedDescription }
    }
    private func prepare() async {
        guard !working else { return }
        working=true; stopping=false; message=""
        do {
            if session == nil { session=try CalibrationSession(endpoint:endpoint) }
            guard let session else { working=false; return }
            review=try await session.review(reference:reference,target:target,seconds:seconds,initialize:initialize)
            if stopping { working=false; return }
            showReview=true
        } catch { message=error.localizedDescription; working=false; await session?.close(); session=nil }
    }
    private func run() async {
        guard let link=session else { working=false; return }
        report=nil
        do {
            try await link.start()
            let limit=ProcessInfo.processInfo.systemUptime+Double(seconds)+40
            while true {
                try await Task.sleep(nanoseconds:600_000_000)
                guard ProcessInfo.processInfo.systemUptime<limit else { throw RemoteConnectionError.transport("Capture timed out. Verify GNSS1 state on the host.") }
                if let r=try await link.poll(stop:stopping) {
                    if report==nil { selected=r.Traces.last?.Clock ?? "" }
                    report=r
                    if r.Finished { break }
                }
            }
        } catch is CancellationError { message="Stopped. No correction applied." }
        catch { message=error.localizedDescription }
        await link.close(); session=nil; working=false; stopping=false
    }
    private func save() {
        guard let r=report, r.Finished else { return }
        let panel=NSSavePanel()
        panel.allowedContentTypes=[.commaSeparatedText]
        panel.nameFieldStringValue="GNSS-calibration.csv"
        if panel.runModal() == .OK, let url=panel.url {
            do { try r.csv.write(to:url,atomically:true,encoding:.utf8) }
            catch { message=error.localizedDescription }
        }
    }
}

struct CalibrationResults: View {
    let r: CalibrationReport
    @Binding var selected: String
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            GeometryReader { bounds in
                Capsule().fill(.quaternary)
                    .overlay(alignment:.leading) {
                        Capsule().fill(.teal).frame(width:bounds.size.width * Double(min(r.Elapsed,r.Seconds)) / Double(r.Seconds))
                    }
            }.frame(height:5).accessibilityLabel("Measurement progress").accessibilityValue("\(r.Elapsed) of \(r.Seconds) seconds")
            HStack {
                Text(r.State).font(.headline)
                Spacer()
                Text("\(r.Elapsed) / \(r.Seconds) s   ·   \(r.Edges) PPS").monospacedDigit()
            }
            Text("\(r.Satellites) SV    ·    \(r.Fixes) fixes    ·    \(r.Pulses) TIM-TP    ·    \(r.PtmPairs) PTM pairs    ·    Max RTT \(r.MaxRttNs) ns").font(.callout)
            if let difference = r.X1MinusRootPpm {
                Text(String(format:"Direct X1 vs PCIe root   %+.5f ppm", difference)).font(.caption.monospacedDigit())
            }
            if r.Supervisor != 0 {
                Text("PPS supervisor 0x\(String(r.Supervisor,radix:16)) · GNSS1 uses a separate timestamp channel.").foregroundStyle(.orange).font(.caption)
            }
            Grid(alignment:.trailing,horizontalSpacing:30,verticalSpacing:7) {
                GridRow {
                    Text("Clock").gridColumnAlignment(.leading)
                    Text("Drift (ppm)"); Text("Correction (ppm)"); Text("RMS (ns)"); Text("Gain (ms/day)")
                }.foregroundStyle(.secondary)
                ForEach(r.Traces) { t in
                    GridRow {
                        Text(t.Clock).fontWeight(.medium)
                        Text(r.Edges<2 ? "…" : String(format:"%+.5f",t.Ppm))
                        Text(t.CorrectionPpm.map { String(format:"%+.5f",$0) } ?? (r.Finished ? "Unavailable" : "Pending"))
                        Text(String(format:"%.1f",t.ResidualNs))
                        Text(String(format:"%+.3f",t.Ppm*86.4))
                    }
                }
            }.monospacedDigit().padding(12).frame(maxWidth:.infinity).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            HStack {
                Text("Accumulated phase · µs").font(.headline)
                Spacer()
                Picker("Clock",selection:$selected) {
                    ForEach(r.Traces) { Text($0.Clock).tag($0.Clock) }
                }.frame(width:210)
            }
            if let t=r.Traces.first(where:{$0.Clock==selected}) {
                Chart {
                    RuleMark(y:.value("Zero",0)).foregroundStyle(.secondary.opacity(0.45))
                    ForEach(t.PhaseNs.indices,id:\.self) { i in
                        LineMark(x:.value("Second",i),y:.value("Phase",t.PhaseNs[i]/1000)).foregroundStyle(.teal)
                    }
                }.chartXScale(domain:0...max(1,t.PhaseNs.count-1)).chartXAxisLabel("Elapsed seconds").frame(minHeight:90,maxHeight:160)
            }
            Text((r.Restored ? "Capture restored. " : "") + "Positive drift means fast. For elapsed time, multiply by 1 + correction / 1,000,000. TGPIO uses the CPU-derived counter.").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength:0)
        }
    }
}
