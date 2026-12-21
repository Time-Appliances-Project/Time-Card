/* SPDX-License-Identifier: BSD-3-Clause */
import Charts
import SwiftUI

private let flowAmber = Color(red: 1, green: 2.0 / 3, blue: 0)

struct LocalTimeFlowView: View {
    @EnvironmentObject private var monitor: TimeCardMonitor
    @State private var history = TimeFlowHistory()
    @State private var receiptUptime: Double?
    private var crossTimestamp: TimeFlowCrossTimestamp? {
        guard let s = monitor.snapshot else { return nil }
        return .init(cardSeconds: s.cardSeconds, cardNanoseconds: s.cardNanoseconds,
                     systemBefore: s.systemTimeBeforeNanoseconds, systemAfter: s.systemTimeAfterNanoseconds)
    }
    var body: some View {
        ScrollView {
            TimeFlowDashboard(host: Host.current().localizedName ?? "This Mac", remote: false,
                connected: monitor.state == .connected, received: monitor.lastUpdated, receiptUptime: receiptUptime,
                selectedSource: monitor.snapshot?.configuredClockSource.map(TimeCardClockControlState.name),
                activeSource: monitor.snapshot.flatMap { s in
                    s.hasValidField(1 << 2) ? TimeCardClockControlState.name((s.clockSelect >> 16) & 0xff) : nil
                }, synchronized: monitor.snapshot?.clockInSync,
                cardSeconds: monitor.snapshot.map { String($0.cardSeconds) }, nanos: monitor.snapshot?.cardNanoseconds,
                utcOffset: monitor.snapshot?.utcOffsetSeconds, offsetValid: monitor.snapshot?.utcOffsetValid,
                crossTimestamp: crossTimestamp, points: history.points)
                .padding(22)
        }
        .onChange(of: monitor.lastUpdated, initial: true) { _, updated in
            // Existing snapshots retain their age when this page opens.
            receiptUptime = updated.flatMap { date in
                let age = Date().timeIntervalSince(date)
                return age >= 0 ? ProcessInfo.processInfo.systemUptime - age : nil
            }
            history.append(crossTimestamp, identity: monitor.selectedServiceID.map(String.init), received: updated)
        }
        .onChange(of: monitor.selectedServiceID) { _, service in
            history.append(nil, identity: service.map(String.init), received: nil)
        }
    }
}

struct RemoteTimeFlowView: View {
    @EnvironmentObject private var remote: RemoteCardMonitor
    private var s: RemoteJSON { remote.snapshot }
    var body: some View {
        TimeFlowDashboard(host: remote.endpoint?.host ?? remote.host, remote: true,
            connected: remote.cardReady, received: remote.lastUpdated, receiptUptime: remote.lastUptime,
            selectedSource: s["clock"]["name"].string, activeSource: s["clock"]["active"].string,
            synchronized: s["clock_sync"].bool, cardSeconds: s["phc_seconds"].string,
            nanos: s["phc_nanoseconds"].int.flatMap(UInt32.init(exactly:)),
            utcOffset: s["utc_offset"].int.flatMap(UInt32.init(exactly:)), offsetValid: s["utc_offset_valid"].bool,
            crossTimestamp: remote.timeFlowCrossTimestamp,
            points: remote.history.compactMap { point in
                point.rawClockDifferenceSeconds.map { TimeFlowPoint(date: point.date, differenceSeconds: $0) }
            })
        if remote.cardReady && remote.timeFlowCrossTimestamp == nil && s["platform"].string == nil && !s["features"].items.contains(.string("time-flow-v1")) {
            Label("Update the hardware Mac's terminal helper to build 5 for host-clock readings and the difference chart.", systemImage: "arrow.down.circle")
                .font(.callout).foregroundStyle(.orange)
        }
    }
}

private struct TimeFlowDashboard: View {
    @State private var availableWidth: CGFloat = 834
    let host: String
    let remote: Bool
    let connected: Bool
    let received: Date?
    let receiptUptime: Double?
    let selectedSource: String?
    let activeSource: String?
    let synchronized: Bool?
    let cardSeconds: String?
    let nanos: UInt32?
    let utcOffset: UInt32?
    let offsetValid: Bool?
    let crossTimestamp: TimeFlowCrossTimestamp?
    let points: [TimeFlowPoint]

    private var phc: String {
        guard let cardSeconds, let nanos else { return "Unavailable" }
        return cardSeconds + String(format: ".%09u", nanos)
    }
    private var hostClock: String {
        guard let crossTimestamp else { return "Unavailable" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: crossTimestamp.hostDate) + " UTC"
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let fresh = TimeFlowFreshness.isFresh(connected: connected, receivedUptime: receiptUptime,
                                                  now: ProcessInfo.processInfo.systemUptime)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Time Flow").font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        Text("Reference to system · \(host)").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(fresh ? "LIVE" : connected ? "STALE / PAUSED" : "DISCONNECTED",
                          systemImage: fresh ? "dot.radiowaves.left.and.right" : "pause.circle")
                        .font(.caption.bold()).foregroundStyle(fresh ? .green : .orange)
                        .padding(9).background(.quaternary, in: Capsule())
                }
                if availableWidth >= 760 {
                    HStack(spacing: 8) {
                        source(fresh); connector("Input", color: .blue, live: fresh && synchronized == true)
                        core(fresh); connector("Read", color: flowAmber, live: fresh)
                        phcNode(fresh); connector("No servo", color: flowAmber, live: false, dashed: true)
                        system(fresh)
                    }
                } else {
                    VStack(spacing: 12) {
                        HStack { source(fresh); core(fresh) }
                        Label("Card clock readout ↓ System-clock link is not enabled", systemImage: "arrow.down")
                            .font(.caption).foregroundStyle(flowAmber)
                        HStack { phcNode(fresh); system(fresh) }
                    }
                }
                HStack(alignment: .top, spacing: 20) {
                    Label("Blue: reference input", systemImage: "arrow.down.left.circle.fill").foregroundStyle(.blue)
                    Label("Amber: time output", systemImage: "arrow.up.right.circle.fill").foregroundStyle(flowAmber)
                    Spacer()
                    Text("Dashed: no active Time Card clock writer").foregroundStyle(.secondary)
                }.font(.caption)
                ControlCenterPanel(title: "Card vs. system clock", subtitle: "Raw PHC minus \(remote ? "remote host" : "host") system time, in seconds. The UTC epoch is unverified.") {
                    HStack(alignment: .firstTextBaseline) {
                        Text(crossTimestamp.map { String(format: "%+.6f s", $0.rawDifferenceSeconds) } ?? "Unavailable")
                            .font(.system(.title2, design: .monospaced).weight(.semibold))
                        Spacer()
                        Text(crossTimestamp.map { "Read window \($0.windowNS) ns" } ?? "No valid driver cross-timestamp")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    if points.isEmpty {
                        ContentUnavailableView("Waiting for paired clock readings", systemImage: "chart.xyaxis.line",
                            description: Text("Clock samples appear here when the hardware host supplies a valid driver cross-timestamp."))
                            .frame(height: 110)
                    } else {
                        Chart(points) { point in
                            PointMark(x: .value("Received", point.date), y: .value("Raw difference (s)", point.differenceSeconds))
                                .foregroundStyle(fresh ? flowAmber : .gray).symbolSize(14)
                        }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .chartYAxisLabel("seconds")
                        .frame(height: 110)
                        .accessibilityLabel("Raw PHC minus hardware host system clock. \(points.count) samples. UTC epoch is unqualified.")
                    }
                    Text("The host samples both clocks before sending the data. Each point represents one received sample. Gaps remain visible.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 16) {
                    Label("Epoch unqualified", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
                    Text("UTC offset metadata: \(utcOffset.map { String($0) + " s" } ?? "unavailable") · \(offsetValid.map { $0 ? "marked valid" : "invalid" } ?? "validity unknown"). Core lock and offset metadata alone do not establish UTC/TAI correctness.")
                        .foregroundStyle(.secondary)
                }.font(.caption)
                Text(received.map { "Last sample received " + $0.formatted(date: .omitted, time: .standard) } ?? "Connect to a Time Card to begin live monitoring.")
                    .font(.caption).foregroundStyle(.secondary)
            }.textSelection(.enabled)
                .background(GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in availableWidth = width }
                })
        }
    }

    private func source(_ fresh: Bool) -> some View {
        node("01  REFERENCE INPUT", icon: "antenna.radiowaves.left.and.right", value: activeSource ?? "Unknown",
             status: "Selected: \(selectedSource ?? "unknown")", detail: "FPGA source readback. Upstream GNSS / SA53 wiring is not inferred.", color: fresh ? .blue : .gray)
    }
    private func core(_ fresh: Bool) -> some View {
        node("02  TIME CARD", icon: "cpu", value: "FPGA clock", status: synchronized.map { $0 ? "Core in sync" : "Not synchronized" } ?? "Sync unknown",
             detail: "Frequency / phase status from the card. Lock does not validate the epoch.", color: fresh ? (synchronized == true ? .green : .orange) : .gray)
    }
    private func phcNode(_ fresh: Bool) -> some View {
        node("03  HARDWARE CLOCK", icon: "clock", value: "Raw PHC", status: phc,
             detail: "Seconds.nanoseconds\nUTC/TAI epoch unqualified", color: fresh ? flowAmber : .gray)
    }
    private func system(_ fresh: Bool) -> some View {
        node(remote ? "04  HOST SYSTEM" : "04  macOS SYSTEM", icon: "desktopcomputer", value: hostClock, status: "Time Card steering OFF",
             detail: remote ? "Remote host clock. The active time service is unknown." : "This Mac. OS time-service ownership is unknown.", color: fresh ? flowAmber : .gray)
    }
    private func node(_ title: String, icon: String, value: String, status: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            Image(systemName: icon).font(.title).foregroundStyle(color)
            Text(value).font(.system(.headline, design: .rounded)).lineLimit(2).minimumScaleFactor(0.75)
            Text(status).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 190, maxHeight: 190, alignment: .topLeading)
        .background(color.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(color.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
    private func connector(_ label: String, color: Color, live: Bool, dashed: Bool = false) -> some View {
        VStack(spacing: 5) {
            if dashed {
                Path { path in path.move(to: CGPoint(x: 0, y: 6)); path.addLine(to: CGPoint(x: 32, y: 6)) }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, dash: [4, 3])).frame(width: 32, height: 12)
            } else {
                Image(systemName: "arrow.right").font(.headline).foregroundStyle(live ? color : .gray)
            }
            Text(label).font(.system(size: 8)).foregroundStyle(.secondary)
        }.frame(width: 32)
        .accessibilityLabel(dashed ? "No system-clock disciplining link" : label + (live ? " live" : " unverified or stale"))
    }
}
