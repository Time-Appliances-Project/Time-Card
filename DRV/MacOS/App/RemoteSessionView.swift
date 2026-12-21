/* SPDX-License-Identifier: BSD-3-Clause */
import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

private extension RemoteSessionPresentation {
    var color: Color {
        switch tone { case .live: .blue; case .neutral: .secondary; case .attention: .orange; case .failure: .red }
    }
    var symbol: String {
        switch tone { case .live: "waveform.circle.fill"; case .neutral: "pause.circle"; case .attention: "clock.badge.exclamationmark"; case .failure: "exclamationmark.triangle" }
    }
}

struct RemoteSessionBanner: View {
    @EnvironmentObject private var remote: RemoteCardMonitor
    var body: some View {
        if let session = remote.hardwareSession {
            HStack(spacing: 12) {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let status = session.presentation(connected: remote.connected)
                    VStack(alignment: .leading, spacing: 4) {
                        Label(session.kind.title + " · " + status.title, systemImage: status.symbol).foregroundStyle(status.color)
                        Text(status.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if remote.sessionActive {
                    Button(remote.stoppingSession ? "Stopping…" : "Stop acquisition") { Task { await remote.stopSession() } }
                        .disabled(remote.busy || remote.stoppingSession)
                }
            }.font(.callout).padding(12).background(.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct RemoteSessionWorkspace: View {
    @EnvironmentObject private var remote: RemoteCardMonitor
    let kind: RemoteSessionKind
    let send: () -> Void
    @State private var exportMessage = ""
    private let amber = Color(red: 1, green: 2.0 / 3, blue: 0)
    var body: some View {
        if let session = remote.hardwareSession, session.kind == kind {
            ControlCenterPanel(title: session.kind.title, subtitle: "Continuous acquisition on the remote host, with bounded retained history") {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let fresh = remote.connected && session.fresh()
                    let status = session.presentation(connected: remote.connected)
                    VStack(alignment: .leading, spacing: 14) {
                        Label(status.title.uppercased(), systemImage: status.symbol)
                            .font(.caption.monospaced()).foregroundStyle(status.color)
                        Text(status.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        switch kind {
                        case .gnss: gnss(session, fresh: fresh)
                        case .atomic: atomic(session, fresh: fresh)
                        case .motion: motion(session, fresh: fresh)
                        case .serial: serial(session)
                        }
                    }
                }
                HStack {
                    Button("Export session JSON…") { export(session) }
                    if kind == .serial {
                        Button("Review hex transmit…", action: send).disabled(!remote.canEdit(.serialSend))
                    }
                }
                if !exportMessage.isEmpty { Text(exportMessage).font(.caption).textSelection(.enabled) }
                Text("One acquisition owns peripheral/configuration I/O. Updated same-user desktop and terminal clients cooperate; close older apps and other hardware utilities first. Core register reads continue. Stop acquisition before other controls.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func gnss(_ session: RemoteSessionStatus, fresh: Bool) -> some View {
        let data = session.value["data"]
        let signals: [ReceiverSatelliteSignal] = fresh ? data["satellites"].items.compactMap { value in
            guard let id = value["id"].string, let constellation = value["constellation"].string else { return nil }
            return .init(source: "Remote live NAV-SAT", constellation: constellation, satelliteID: id,
                cn0: value["cn0"].int.flatMap { (0...99).contains($0) ? $0 : nil },
                elevation: value["elevation"].int.flatMap { (-90...90).contains($0) ? $0 : nil },
                azimuth: value["azimuth"].int.flatMap { (0..<360).contains($0) ? $0 : nil },
                usedInFix: value["used"].bool, quality: "Checksum-valid remote NAV-SAT", flags: nil)
        } : []
        return VStack(alignment: .leading, spacing: 12) {
            // The reusable map includes its own header and legend, in addition
            // to the 260-point plot. Let its full intrinsic height participate.
            ReceiverSatelliteSkyMapView(signals: signals)
            if signals.isEmpty { Text(session.active && remote.connected ? "Waiting for fresh, complete NAV-SAT geometry." : "Live geometry is hidden. Start a new session to resume the sky map.").foregroundStyle(.secondary) }
            row("Receiver", data["identity"]); row("Navigation", data["navigation"])
            row("Survey-in", data["survey"])
            row("Survey minimum (s)", data["survey_minimum_seconds"]); row("Survey accuracy limit (m)", data["survey_accuracy_limit_m"])
            ForEach(data["rf"].items, id: \.self) { Text($0.display).font(.callout).textSelection(.enabled) }
            DisclosureGroup("Receiver time evidence (not PHC epoch qualification)") { json(data["receiver_time"]) }
            DisclosureGroup("UART diagnostics · \(data["uart_errors"].display) error windows recorded") {
                row("UART error windows (cumulative)", data["uart_errors"])
                row("Rejected UBX frames (cumulative)", data["bad_frames"])
                row("Maximum read gap (ms)", data["maximum_read_gap_ms"])
                Text("These counters cover the entire acquisition, including startup. They are not active alarm flags. An error invalidates affected receiver evidence until fresh valid messages arrive.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Geometry and receiver fields expire independently on the hardware host. SSH delivery and valid GNSS time do not prove the PHC epoch or synchronize this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func atomic(_ session: RemoteSessionStatus, fresh: Bool) -> some View {
        let data = session.value["data"]
        let values = data["atomic"]["values"].fields.compactMapValues(\.string)
        let snapshot = SA53Snapshot(capturedAt: .now, serviceID: 0, values: values, warnings: [])
        return VStack(alignment: .leading, spacing: 12) {
            ClockLoopDiagram.sa53(snapshot, historical: !fresh)
            Chart(Array(remote.sessionHistory.samples.enumerated()), id: \.offset) { _, sample in
                if let elapsed = sample["elapsed_seconds"].double, let phase = sample["data"]["phase_ns"].double, phase.isFinite {
                    PointMark(x: .value("Host session seconds", elapsed), y: .value("Phase (ns)", phase)).foregroundStyle(.blue)
                }
            }.frame(height: 180).chartYAxisLabel("ns")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180))], spacing: 12) {
                PeripheralMetric(title: "PPS input", value: flag(snapshot.boolean("PpsInDetected"), yes: "Detected", no: "Absent"), detail: fresh ? "Live oscillator readback" : "Historical, not current PPS evidence", color: fresh ? .blue : .secondary)
                PeripheralMetric(title: "Physics lock", value: flag(snapshot.boolean("Locked"), yes: "Locked", no: "Acquiring"), detail: "SA53 internal lock", color: fresh ? .blue : .secondary)
                PeripheralMetric(title: "PPS discipline", value: flag(snapshot.boolean("DisciplineLocked"), yes: "Locked", no: "Not locked"), detail: "Distinct from physics lock", color: fresh ? .blue : .secondary)
            }
            row("Alarms", data["alarms"]); row("Qualified phase (ns)", data["phase_ns"])
            Text((fresh ? "" : "Historical qualification: ") + snapshot.phaseQualification).font(.caption).foregroundStyle(.secondary)
            SA53DiagnosticsView(warnings: data["atomic"]["warnings"].items.map(\.display))
            DisclosureGroup("All oscillator telemetry") { json(data["atomic"]["values"]) }
            Text("SA53 queries are serialized. Phase is withheld without valid PPS/discipline conditions. This diagnostic trend is not an Allan-deviation measurement.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func flag(_ value: Bool?, yes: String, no: String) -> String {
        value.map { $0 ? yes : no } ?? "Unavailable"
    }
    private func motion(_ session: RemoteSessionStatus, fresh: Bool) -> some View {
        let sample = session.value["data"]["motion"].decode(MotionSample.self)
        let frame = MotionFrame(windows: false, profile: remote.snapshot["board_profile"].int, chip: sample?.sensorName)
        let orientation = fresh ? sample?.quaternion : nil
        return VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300))], spacing: 16) {
                MotionBoardScene(quaternion: orientation, frame: frame, isSnapshot: !fresh).id(remote.selectedService).frame(height: 260)
                Chart(Array(remote.sessionHistory.samples.enumerated()), id: \.offset) { _, item in
                if let elapsed = item["elapsed_seconds"].double, let motion = item["data"]["motion"].decode(MotionSample.self),
                   let vibration = motion.vibration, vibration.isFinite {
                    PointMark(x: .value("Host session seconds", elapsed), y: .value("Linear acceleration (m/s²)", vibration)).foregroundStyle(.blue)
                }
                }.frame(height: 220).chartYAxisLabel("m/s²")
            }
            Text(frame.hint).font(.caption).foregroundStyle(.secondary)
            Text("Low-rate acceleration-magnitude trend, up to 240 samples. Not a high-rate vibration spectrum, calibrated RMS instrument, or precision sample clock.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("IMU report and calibration flags") { json(session.value["data"]["motion"]) }
        }
    }
    private func serial(_ session: RemoteSessionStatus) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { row("UART", session.value["port"]); row("Baud (8N1)", session.value["baud"]) }
            row("Received bytes", session.value["data"]["received_bytes"])
            row("UART errors", session.value["data"]["uart_errors"])
            row("Bytes no longer retained", session.value["dropped_event_bytes"])
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(session.value["events"].items, id: \.self) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(event["direction"].display) · \(event["elapsed_seconds"].display) s · \(event["bytes"].display) bytes · \(event["outcome"].display)")
                                .foregroundStyle(event["direction"].string == "TX" ? amber : .blue)
                            Text(event["hex"].display).textSelection(.enabled)
                            Text(printable(event["hex"].string ?? "")).foregroundStyle(.secondary).textSelection(.enabled)
                        }.font(.caption.monospaced())
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 280)
            Text("Blue RX · Amber TX. Hex transmission requires its own exact APPLY review and is bound to this session. Raw bytes can change receiver settings; a successful send is not a device acknowledgement. No automatic retries.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func printable(_ hex: String) -> String {
        guard let bytes = try? RemoteSessionSpec.transmitBytes(hex) else { return "" }
        return String(bytes.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "·" })
    }
    private func row(_ name: String, _ value: RemoteJSON) -> some View {
        HStack(alignment: .top) { Text(name).foregroundStyle(.secondary); Spacer(); Text(value.display).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(.callout)
    }
    private func json(_ value: RemoteJSON) -> some View {
        ForEach(value.fields.keys.sorted(), id: \.self) { key in row(key, value[key]) }
    }
    private func export(_ session: RemoteSessionStatus) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "TimeCard-remote-\(kind.rawValue)-session.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try RemoteFiles.export(session.exportRecord(host: remote.endpoint?.host ?? "", connected: remote.connected,
                history: remote.sessionHistory.samples), to: url)
            exportMessage = "Saved " + url.path
        } catch { remote.reportFileError(error) }
    }
}
