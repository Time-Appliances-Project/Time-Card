// SPDX-License-Identifier: BSD-3-Clause
import SwiftUI
import UniformTypeIdentifiers

struct Logbook:View {
    @Environment(Monitor.self) private var model
    @State private var importing=false
    @State private var pending:Recording?
    var body:some View {
        Text("Saved traces").font(.title2.bold())
        Button { importing=true } label: {
            Label("Import CSV or PTP capture",systemImage:"square.and.arrow.down").frame(maxWidth:.infinity)
        }.buttonStyle(.bordered)
        Text("Open a time_s,te_ns CSV or classic Ethernet pcap. Records are processed locally.").font(.caption).foregroundStyle(Color.quiet)
        if model.recordings.isEmpty {
            ContentUnavailableView("No traces yet",systemImage:"waveform",description:Text("Save a clock trace, run a servo experiment or import a CSV."))
        }
        ForEach(model.recordings) { entry in
            NavigationLink {
                RecordingView(entry:entry)
            } label: {
                HStack {
                    VStack(alignment:.leading,spacing:6) {
                        Text(entry.name).font(.headline).lineLimit(2)
                        Text(entry.created.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(Color.quiet)
                        Text("\(entry.points.count) samples").font(.caption2).foregroundStyle(Color.aqua)
                    }
                    Spacer()
                    Image(systemName:"chevron.right")
                }.panel()
            }.buttonStyle(.plain)
                .contextMenu { Button("Delete",role:.destructive) { pending=entry } }
        }
        .confirmationDialog("Remove this recording?",isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),titleVisibility:.visible) {
            Button("Delete recording",role:.destructive) {
                do { try model.persist(model.recordings.filter { $0.id != pending?.id }) }
                catch { model.issue=error.localizedDescription }
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.commaSeparatedText,.plainText,UTType(filenameExtension:"pcap") ?? .data]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let isPcap = url.pathExtension.lowercased() == "pcap"
                let limit = isPcap ? 8_000_000 : 2_000_000
                guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) <= limit
                else { throw StudioIssue("Choose a capture under 8 MB or a CSV under 2 MB.") }
                let name=url.deletingPathExtension().lastPathComponent
                if isPcap {
                    let (summary,points)=try PacketReader.read(Data(contentsOf:url))
                    try model.save(name:"PTP · "+name,points:points,summary:summary)
                } else {
                    let points = try Recording.parse(String(contentsOf:url,encoding:.utf8))
                    try model.save(name:name,points:points)
                }
            } catch { model.issue=error.localizedDescription }
        }
    }
}

struct RecordingView:View {
    let entry: Recording
    @State private var centered=false
    @State private var file: URL?
    @State private var error:String?
    var body:some View {
        let stats = Statistics(entry.points)
        let adjusted = centered ? entry.points.map { Point(time:$0.time,ns:$0.ns-stats.mean) } : entry.points
        let shown=Statistics(adjusted)
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Text(entry.name).font(.title2.bold())
                Text("\(entry.points.count) samples • \(entry.created.formatted())").font(.caption).foregroundStyle(Color.quiet)
                if let packet=entry.packetSummary {
                    VStack(alignment:.leading,spacing:8) {
                        Text("PTP DOMAIN " + String(packet.domain)).eyebrow()
                        Text(packet.source).font(.caption.monospaced())
                        LabeledContent("Sync messages",value:String(packet.sync))
                        LabeledContent("Follow-ups paired",value:String(packet.paired))
                        LabeledContent("Missing follow-ups",value:String(packet.missing))
                        LabeledContent("Announce",value:String(packet.announces))
                        LabeledContent("Domain requests / responses",value:"\(packet.requests) / \(packet.responses)")
                        LabeledContent("Median Sync period",value:duration(packet.period))
                        Text("Showing interarrival error for the busiest of \(packet.streams) Sync streams. This measures packet spacing.").font(.caption).foregroundStyle(Color.quiet)
                    }.panel()
                }
                VStack {
                    Trace(points:adjusted,color:.aqua).frame(height:245)
                    Toggle("Remove mean",isOn:$centered)
                }.panel()
                Metrics(points:adjusted)
                VStack(spacing:12) {
                    LabeledContent("Mean",value:duration(shown.mean))
                    LabeledContent("Standard deviation",value:duration(shown.deviation))
                    LabeledContent("Peak to peak",value:duration(shown.span))
                    LabeledContent("Max absolute error",value:duration(shown.peak))
                }.monospacedDigit().panel()
                if entry.packetSummary == nil {
                    let rows=Stability.measure(adjusted)
                    if !rows.isEmpty {
                        Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:10) {
                            GridRow { Text("τ (s)");Text("MTIE");Text("ADEV") }.eyebrow()
                            ForEach(rows) { row in
                                GridRow {
                                    Text(String(format:"%.3g",row.tau))
                                    Text(duration(row.mtie))
                                    Text(String(format:"%.2e",row.adev))
                                }.font(.caption.monospacedDigit())
                            }
                        }.panel()
                    } else {
                        Text("Stability metrics require at least five samples with intervals within 2% of the mean.").font(.caption).foregroundStyle(Color.quiet)
                    }
                }
                if let file {
                    ShareLink(item:file) { Label("Share original CSV",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity) }.buttonStyle(.bordered)
                }
                if let error { Text(error) }
            }.padding(16)
        }.background(Color.ink).navigationTitle("Analysis")
        .task {
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("Phase-\(entry.id).csv")
            do { try Data(entry.csv.utf8).write(to:url,options:[.atomic,.completeFileProtection]); file=url }
            catch { self.error=error.localizedDescription }
        }
    }
}

struct Connections:View {
    @Environment(Monitor.self) private var model
    @Binding var pairing:Bool
    var body:some View {
        @Bindable var model=model
        VStack(alignment:.leading,spacing:14) {
            Label("Timing gateway",systemImage:"lock.shield").font(.headline)
            Text(model.address ?? "Demo • simulated instruments").font(.title3.monospacedDigit())
            Text("A read-only connection brings clock measurements to this device. SSH keys stay on your gateway.").foregroundStyle(Color.quiet).font(.callout)
            Button { pairing=true } label: { Label("Pair gateway",systemImage:"link").frame(maxWidth:.infinity) }
                .buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
            if model.connected { Button("Switch to demo") { model.demo() } }
            if let saved=Pairing.saved(),let config=try? Pairing(saved) {
                Button("Reconnect to saved gateway") { model.connect(config) }
                Button("Forget pairing",role:.destructive) {
                    do { try Pairing.forget(); model.demo() } catch { model.issue=error.localizedDescription }
                }
            }
        }.panel()
        VStack(alignment:.leading,spacing:12) {
            Text("Monitoring").font(.headline)
            Stepper("Refresh delay   \(model.interval) s",value:$model.interval,in:1...60)
            LabeledContent("Phase alarm",value:duration(model.threshold))
            Slider(value:Binding(get:{log10(model.threshold)},set:{model.threshold=pow(10,$0)}),in:0...11)
                .accessibilityLabel("Phase alarm limit")
            Text("Foreground only. Each reading compares a clock with its own host. Unverified lock and unavailable telemetry stay unknown.").font(.caption).foregroundStyle(Color.quiet)
        }.panel()
        VStack(alignment:.leading,spacing:8) {
            Text("Time Card Studio").font(.headline)
            Text("Time Appliances Project   •   1.0").foregroundStyle(Color.aqua)
            Text("With thanks to ISPCS, Wi-Wi Stamp and OCP TAP.").font(.caption).foregroundStyle(Color.quiet)
            Link("Setup guide",destination:URL(string:"https://github.com/Time-Appliances-Project/Time-Card/tree/master/DRV/iOS")!)
            Link("Privacy policy",destination:URL(string:"https://github.com/Time-Appliances-Project/Time-Card/blob/master/DRV/MacOS/docs/APP-PRIVACY-POLICY.md")!)
        }.panel()
    }
}

struct PairView:View {
    @Environment(Monitor.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code=""
    @State private var error:String?
    @State private var checking=false
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("HTTPS pairing code",text:$code).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let pairing=try? Pairing(code) { LabeledContent("Gateway",value:pairing.address.host ?? "") }
                    if let error { Text(error).foregroundStyle(Color.amber) }
                } header: { Text("Pair a timing gateway") } footer: {
                    Text("Paste the contents of pairing.txt from your trusted host. Studio checks the certificate and stores your code in this device’s Keychain. Never share a pairing code.")
                }
                Button {
                    checking=true
                    let text=code
                    Task {
                        defer { checking=false }
                        do {
                            let config=try Pairing(text)
                            _ = try await PinnedSession(config).fetch()
                            try Pairing.save(text)
                            model.connect(config)
                            dismiss()
                        } catch { self.error=(error as? StudioIssue)?.errorDescription ?? "Could not verify this gateway. Check the pairing and local network." }
                    }
                } label: {
                    if checking { ProgressView("Verifying…") } else { Text("Verify and connect") }
                }.disabled(checking || code.isEmpty)
                if !model.connected, let saved=Pairing.saved(),let config=try? Pairing(saved) {
                    Button("Resume saved session") { model.connect(config);dismiss() }.disabled(checking)
                }
            }.navigationTitle("Connect").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { dismiss() }.disabled(checking) }
        }.interactiveDismissDisabled(checking)
    }
}
struct AlarmView:View {
    @Environment(Monitor.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                if model.alarms.isEmpty { Text("No threshold crossings or lock losses this session.") }
                ForEach(Array(model.alarms.enumerated()),id:\.offset) { _,line in
                    Label(line,systemImage:"exclamationmark.triangle").font(.subheadline)
                }
                Button("Clear alarms") { model.alarms.removeAll() }.disabled(model.alarms.isEmpty)
            }.navigationTitle("Session alarms").toolbar { Button("Done") { dismiss() } }
        }
    }
}
