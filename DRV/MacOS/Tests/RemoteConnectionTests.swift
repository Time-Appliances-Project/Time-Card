/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Darwin

private final class MockBridge: RemoteBridgeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [RemoteJSON] = []
    var reply: RemoteJSON = .null
    var failure = false
    var delay: Double = 0
    var responder: ((RemoteJSON) -> RemoteJSON)?
    private(set) var closed = false
    var operations: [String] { lock.lock(); defer { lock.unlock() }; return requests.compactMap { $0["op"].string } }
    var lastRequest: RemoteJSON? { lock.lock(); defer { lock.unlock() }; return requests.last }
    func request(_ request: RemoteJSON) throws -> RemoteJSON {
        lock.lock(); requests.append(request); let value = reply, failed = failure, wait = delay, responder = responder; lock.unlock()
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        if failed { throw RemoteConnectionError.transport("Fixture disconnected") }
        return responder?(request) ?? value
    }
    func close() { lock.lock(); closed = true; lock.unlock() }
}

@main enum RemoteConnectionTests {
    static func ok(_ data: RemoteJSON) -> RemoteJSON { .object(["protocol": .integer(1), "ok": .bool(true), "data": data]) }
    static func snapshot(service: String = "18446744073709551614") -> RemoteJSON {
        .object(["connected": .bool(true), "service": .string(service),
                 "cards": .array([.object(["id": .string(service), "name": .string("Fixture")])]),
                 "phc_seconds": .string("9007199254740993"), "phc_nanoseconds": .integer(987654321),
                 "clock_sync": .bool(true), "sample_window_ns": .integer(1_000),
                 "capabilities": .array([.string("Clock source")])])
    }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }
    static func rejects(_ message: String, _ body: () throws -> Void) {
        do { try body(); fatalError("Accepted " + message) } catch {}
    }
    static func fixture(_ mode: String) {
        while readLine() != nil {
            if mode == "hang" { Thread.sleep(forTimeInterval: 10); continue }
            if mode == "exit" { return }
            if mode == "stderr" { FileHandle.standardError.write(Data(repeating: 65, count: 100_000)) }
            let data = Data("{\"protocol\":1,\"ok\":true,\"data\":{\"fixture\":true}}\n".utf8)
            if mode == "large" { FileHandle.standardOutput.write(Data(repeating: 65, count: 2_100_000)); continue }
            if mode == "multi" { FileHandle.standardOutput.write(data + data); continue }
            if mode == "malformed" { FileHandle.standardOutput.write(Data("not JSON\n".utf8)); continue }
            if mode == "protocol" { FileHandle.standardOutput.write(Data("{\"protocol\":2,\"ok\":true}\n".utf8)); continue }
            if mode == "split" {
                FileHandle.standardOutput.write(data.prefix(10)); Thread.sleep(forTimeInterval: 0.02)
                FileHandle.standardOutput.write(data.dropFirst(10))
            } else { FileHandle.standardOutput.write(data) }
        }
        if mode == "eof", CommandLine.arguments.count == 4 {
            try? Data("graceful EOF".utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .withoutOverwriting)
        }
    }
    @MainActor static func main() async throws {
        if let index = CommandLine.arguments.firstIndex(of: "--fixture") { fixture(CommandLine.arguments[index + 1]); return }
        let endpoint = RemoteEndpoint(host: "test-user@host.example")
        for host in ["", "-oProxyCommand=id", "user@host;id", "user host", "host\n", "$(id)", "host/path", "host'quote"] {
            rejects("unsafe SSH host \(host)") { try RemoteEndpoint(host: host).validate() }
        }
        for host in ["macpro", "user@192.0.2.1", "user@[::1]"] { try RemoteEndpoint(host: host).validate() }
        rejects("relative helper") { try RemoteEndpoint(host: "macpro", bridge: "bin/helper").validate() }
        rejects("helper newline") { try RemoteEndpoint(host: "macpro", bridge: "/a\nb").validate() }
        let quoted = try RemoteEndpoint(host: "macpro", bridge: "/Applications/Name's App/helper;literal").arguments(control: true)
        check(quoted.last == "'/Applications/Name'\\''s App/helper;literal' --control", "Shell-safe helper quoting")
        check(quoted.contains("StrictHostKeyChecking=yes") && quoted.contains("BatchMode=yes") && quoted.contains("ForwardAgent=no"), "SSH security flags")
        let windows = try RemoteEndpoint(host: "user@windows", bridge: "C:/Program Files/Time Card/a'b.exe").arguments(control: true)
        check(windows.last?.hasPrefix("powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand ") == true, "Windows helper uses an encoded PowerShell command")
        let command = windows.last!.components(separatedBy: " ").last!
        check(String(data: Data(base64Encoded: command)!, encoding: .utf16LittleEndian) == "& 'C:/Program Files/Time Card/a''b.exe' --control", "Windows helper path quoting and control flag")
        let linux = try RemoteEndpoint(host: "user@linux", bridge: "/usr/local/bin/timecard-remote-bridge").arguments(control: false)
        check(linux.last == "'/usr/local/bin/timecard-remote-bridge'", "Linux helper command")
        let encoded = try JSONEncoder().encode(snapshot())
        let decoded = try JSONDecoder().decode(RemoteJSON.self, from: encoded)
        check(decoded["phc_seconds"].string == "9007199254740993", "PHC precision")
        check(decoded["service"].string == "18446744073709551614", "64-bit service precision")
        check(decoded["unknown"] == .null && decoded["unknown"].bool == nil, "Missing is unavailable, not false")
        check(RemoteJSON.clean("a\u{1b}b\u{202e}c") == "a b c", "Display sanitization")
        let generation = UUID(), service = "123"
        let reviewData: RemoteJSON = .object(["token": .string("token"), "service": .string(service), "summary": .string("Read"), "detail": .string("Fixture"), "expires_seconds": .integer(120)])
        let review = try RemoteReview(data: reviewData, endpoint: endpoint, service: service, generation: generation, started: 100)
        check(review.permits(typed: "APPLY", endpoint: endpoint, service: service, generation: generation, now: 220), "Review within deadline")
        for now in [99.0, 220.01, .nan, .infinity] { check(!review.permits(typed: "APPLY", endpoint: endpoint, service: service, generation: generation, now: now), "Expired/invalid time rejected") }
        check(!review.permits(typed: "apply", endpoint: endpoint, service: service, generation: generation, now: 101), "Exact confirmation")
        check(!review.permits(typed: "APPLY", endpoint: endpoint, service: "456", generation: generation, now: 101), "Service binding")
        check(!review.permits(typed: "APPLY", endpoint: .init(host: "other"), service: service, generation: generation, now: 101), "Host binding")
        check(!review.permits(typed: "APPLY", endpoint: endpoint, service: service, generation: UUID(), now: 101), "Session binding")
        rejects("review service mismatch") { _ = try RemoteReview(data: reviewData, endpoint: endpoint, service: "456", generation: generation, started: 100) }
        print("PASS endpoint, wire precision, sanitization and review invariants")

        let request: RemoteJSON = .object(["op": .string("snapshot")])
        func transport(_ mode: String, timeout: Double = 1) throws -> RemoteSSHTransport {
            try .init(endpoint: endpoint, control: false, timeout: timeout,
                      executable: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path,
                      testArguments: ["--fixture", mode])
        }
        for mode in ["valid", "split", "stderr"] {
            let bridge = try transport(mode)
            let first = try bridge.request(request)
            check(first["data"]["fixture"].bool == true, "Transport \(mode)")
            let second = try bridge.request(request)
            check(second["data"]["fixture"].bool == true, "Persistent transport \(mode)")
            bridge.close()
            rejects("request after close") { _ = try bridge.request(request) }
        }
        for mode in ["exit", "multi", "large", "malformed", "protocol", "hang"] {
            let bridge = try transport(mode, timeout: 0.3), start = ProcessInfo.processInfo.systemUptime
            rejects("transport \(mode)") { _ = try bridge.request(request) }
            check(ProcessInfo.processInfo.systemUptime - start < 2, "Bounded \(mode)")
            rejects("automatic reconnect") { _ = try bridge.request(request) }
        }
        let cancelled = try transport("hang", timeout: 5)
        let inflight = Task.detached { try cancelled.request(request) }
        try await Task.sleep(for: .milliseconds(50)); cancelled.close()
        do { _ = try await inflight.value; fatalError("Cancellation accepted a response") } catch {}
        print("PASS persistent pipes, chunking, stderr backpressure, EOF, bounds, protocol, timeout, cancellation, no retry")
        let eofMarker = FileManager.default.temporaryDirectory.appendingPathComponent("TimeCard-EOF-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: eofMarker) }
        let graceful = try RemoteSSHTransport(endpoint: endpoint, control: false, timeout: 2,
            executable: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path,
            testArguments: ["--fixture", "eof", eofMarker.path])
        _ = try graceful.request(request); graceful.close()
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: eofMarker.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        check(FileManager.default.fileExists(atPath: eofMarker.path), "Transport close delivers EOF for helper cleanup")
        print("PASS graceful transport EOF cleanup before child termination")

        let fixtureDir = FileManager.default.temporaryDirectory.appendingPathComponent("TimeCardRemoteTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixtureDir) }
        let profileURL = fixtureDir.appendingPathComponent("profile.json")
        try RemoteFiles.export(snapshot(), to: profileURL)
        let imported = try RemoteFiles.readProfile(profileURL)
        check(imported == snapshot(), "Profile round trip")
        rejects("overwrite") { try RemoteFiles.export(snapshot(), to: profileURL) }
        let link = fixtureDir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: profileURL)
        rejects("profile symlink") { _ = try RemoteFiles.readProfile(link) }
        rejects("directory profile") { _ = try RemoteFiles.readProfile(fixtureDir) }
        let oversized = fixtureDir.appendingPathComponent("large.json")
        try Data(repeating: 32, count: 65_537).write(to: oversized)
        rejects("oversize profile") { _ = try RemoteFiles.readProfile(oversized) }
        let attributes = try FileManager.default.attributesOfItem(atPath: profileURL.path)
        check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Private export permissions")
        print("PASS bounded profile import, private export, symlink/overwrite protections")

        let suite = "TimeCardRemoteTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Restore only the preferences this test's monitor intentionally touches.
        let keys = [RemoteConnectionPreferences.modeKey, "timeCardRemoteHost", "timeCardRemoteBridge"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } } }
        let mock = MockBridge(); mock.reply = ok(snapshot())
        let monitor = RemoteCardMonitor(defaults: defaults, startTimer: false, factory: { _, _ in mock })
        check(monitor.allowControl, "Desktop remote connection is usable by default")
        monitor.allowControl = false // The transport's diagnostic observer mode remains supported.
        monitor.setSelected(true); monitor.host = endpoint.host
        await monitor.connect()
        check(monitor.cardReady && !monitor.controlsEnabled && monitor.isFresh(), "Observe-only initial connection")
        check(!monitor.beginEditor(), "Observe-only editor blocked")
        await monitor.prepare(.source, args: ["3"])
        check(mock.operations == ["snapshot"], "Observe-only operations never sent")
        check(monitor.timeFlowCrossTimestamp == nil && monitor.history.last?.rawClockDifferenceSeconds == nil,
              "Older helper does not invent a host clock")
        var flow = snapshot().fields
        flow["phc_seconds"] = .string("1800000000"); flow["phc_nanoseconds"] = .integer(51)
        flow["system_before_ns"] = .string("1800000000000000000")
        flow["system_after_ns"] = .string("1800000000000000100")
        mock.reply = ok(.object(flow)); await monitor.refresh()
        check(monitor.timeFlowCrossTimestamp?.midpoint == 1_800_000_000_000_000_050,
              "Remote Time Flow uses exact host cross-timestamps, not client time or network latency")
        check(abs((monitor.history.last?.rawClockDifferenceSeconds ?? 1) - 1e-9) < 1e-18,
              "Remote graph preserves nanosecond delta at Unix epoch")
        flow["system_after_ns"] = .string("1")
        mock.reply = ok(.object(flow)); await monitor.refresh()
        check(monitor.timeFlowCrossTimestamp == nil && monitor.history.last?.rawClockDifferenceSeconds == nil,
              "Malformed paired clocks withheld without losing other telemetry")
        check(!monitor.isFresh(at: (monitor.lastUptime ?? 0) + 7), "Stale detection")
        mock.reply = ok(.object(["page": .string("profiles"), "profile": .object([:])]))
        await monitor.captureProfile()
        check(monitor.records["profiles"] != nil, "Observe profile capture")
        monitor.disconnect(); check(!monitor.cardReady && !monitor.isFresh() && mock.closed, "Disconnect disables controls/freshness")
        mock.reply = ok(snapshot()); monitor.allowControl = true
        await monitor.connect()
        check(monitor.beginEditor(), "Explicit control session editor")
        let count = mock.operations.count
        await monitor.refresh(); check(mock.operations.count == count, "Core polling paused while editing")
        var targetReview = reviewData.fields; targetReview["service"] = .string(monitor.selectedService!)
        mock.reply = ok(.object(["review": .object(targetReview)]))
        await monitor.prepare(.source, args: ["3"])
        check(monitor.canApply("APPLY") && !monitor.canApply("yes"), "Prepared confirmation")
        mock.reply = ok(.object(["page": .string("timing"), "successful": .bool(true)]))
        await monitor.apply("APPLY"); await monitor.apply("APPLY")
        check(mock.operations.filter { $0 == "apply" }.count == 1, "Single-use application")
        check(monitor.records["timing"] != nil && !monitor.editing, "Readback retained")
        mock.reply = ok(snapshot(service: "456"))
        await monitor.refresh()
        check(!monitor.connected && monitor.errorMessage.contains("mismatch"), "Remote identity mismatch disconnects")
        mock.reply = ok(snapshot()); await monitor.connect()
        mock.failure = true; await monitor.refresh()
        check(!monitor.connected && !monitor.controlsEnabled, "Failure disables controls")
        let failedCount = mock.operations.count
        await monitor.refresh(); check(mock.operations.count == failedCount, "No automatic retry")
        mock.failure = false; mock.delay = 0.1; mock.reply = ok(snapshot())
        let pendingConnect = Task { await monitor.connect() }
        try await Task.sleep(for: .milliseconds(20)); monitor.disconnect()
        await pendingConnect.value
        check(!monitor.connected && !monitor.busy, "Discard late response after disconnect")
        check(!monitor.message.contains("unknown outcome"), "Disconnect during discovery has no hardware-write warning")
        mock.delay = 0; mock.reply = ok(snapshot()); await monitor.connect()
        mock.delay = 0.1
        let pendingRead = Task { await monitor.refresh() }
        try await Task.sleep(for: .milliseconds(20)); monitor.disconnect()
        await pendingRead.value
        check(!monitor.message.contains("unknown outcome"), "Routine core polling cannot imply an unknown write")
        mock.delay = 0; mock.reply = ok(snapshot()); await monitor.connect()
        check(monitor.beginEditor(for: .source), "Review before in-flight apply disconnect")
        mock.reply = ok(.object(["review": .object(targetReview)]))
        await monitor.prepare(.source, args: ["3"])
        mock.delay = 0.1; mock.reply = ok(.object(["page": .string("timing"), "successful": .bool(true)]))
        let pendingApply = Task { await monitor.apply("APPLY") }
        try await Task.sleep(for: .milliseconds(20)); monitor.disconnect()
        await pendingApply.value
        check(monitor.message.contains("outcome may be unknown"), "Disconnect during reviewed apply preserves uncertainty")
        print("PASS monitor observe/control gates, freshness, profile capture, pause, single-use review, identity checks, failure and generation isolation")
        mock.delay = 0; mock.reply = ok(snapshot())
        await monitor.connect()
        check(!monitor.canEdit(.liveGNSS), "Legacy helper cannot start sessions")
        monitor.disconnect()
        var capable = snapshot().fields; capable["features"] = .array([.string("sessions-v1"), .string("serial-tx-v1"), .string("monitoring-v1")])
        mock.reply = ok(.object(capable)); await monitor.connect()
        check(monitor.canEdit(.liveSerial), "New helper advertises acquisition")
        let sessionID = UUID().uuidString
        var stream: [String: RemoteJSON] = ["id": .string(sessionID), "service": .string(monitor.selectedService!),
            "kind": .string("serial"), "state": .string("running"), "sequence": .integer(1),
            "elapsed_seconds": .integer(1), "age_ms": .integer(10), "message": .string("Fixture acquiring")]
        check(monitor.beginEditor(for: .liveSerial), "Start session editor")
        mock.reply = ok(.object(["review": .object(targetReview)]))
        await monitor.prepare(.liveSerial, args: ["0", "115200"])
        mock.reply = ok(.object(["page": .string("session"), "session": .object(stream)]))
        await monitor.apply("APPLY")
        check(monitor.sessionActive && monitor.hardwareSession?.fresh() == true && !monitor.canEdit(.led), "Session owns configuration I/O")
        let beforeCapture = mock.operations.count
        await monitor.captureProfile(); check(mock.operations.count == beforeCapture, "Profile cannot compete with stream")
        check(!monitor.beginEditor(for: .liveMotion) && monitor.beginEditor(for: .serialSend), "Only session TX editor allowed")
        mock.reply = ok(.object(["review": .object(targetReview)]))
        await monitor.prepare(.serialSend, args: [String(repeating: "aa ", count: 256)])
        check(mock.lastRequest?["session"].string == sessionID && monitor.canApply("APPLY"), "Maximum TX review is bound to exact stream")
        stream["sequence"] = .integer(2); stream["elapsed_seconds"] = .integer(2)
        mock.reply = ok(.object(["page": .string("session"), "session": .object(stream)]))
        await monitor.readSession()
        check(mock.operations.last == "session-read" && monitor.canApply("APPLY"), "Heartbeat continues during review without invalidating it")
        stream["state"] = .string("stopped"); stream["age_ms"] = .null
        mock.reply = ok(.object(["page": .string("session"), "session": .object(stream)]))
        await monitor.stopSession()
        check(!monitor.sessionActive && !monitor.canApply("APPLY") && monitor.review == nil, "Stop revokes pending TX")
        await monitor.cancelEditor()
        check(monitor.canEdit(.led), "Controls resume after confirmed stop")
        // A server cannot replace a running acquisition under the same SSH channel.
        check(monitor.beginEditor(for: .liveSerial), "Second start editor")
        mock.reply = ok(.object(["review": .object(targetReview)]))
        await monitor.prepare(.liveSerial, args: ["0", "115200"])
        stream["state"] = .string("running"); stream["age_ms"] = .integer(0); stream["id"] = .string(UUID().uuidString)
        mock.reply = ok(.object(["page": .string("session"), "session": .object(stream)]))
        await monitor.apply("APPLY")
        stream["id"] = .string(UUID().uuidString)
        mock.reply = ok(.object(["page": .string("session"), "session": .object(stream)]))
        await monitor.readSession()
        check(!monitor.connected && !monitor.sessionActive && monitor.errorMessage.contains("identity"), "Mismatched stream fails closed")
        check(monitor.message.contains("cleanup is not confirmed"), "Transport/protocol failure retains acquisition cleanup warning")
        let presentationService = stream["service"]!.string!
        let running = try RemoteSessionStatus(.object(stream), service: presentationService, received: 10)
        check(running.presentation(connected: true, at: 10).tone == .live, "Live presentation")
        check(running.presentation(connected: true, at: 20).title == "Awaiting fresh data", "Stale presentation")
        check(running.presentation(connected: false, at: 10).detail.contains("not been confirmed"), "Disconnected state never reuses acquiring message")
        let liveExport = running.exportRecord(host: endpoint.host, connected: true, history: [], at: 10)
        let retainedExport = running.exportRecord(host: endpoint.host, connected: false, history: [], at: 11)
        check(liveExport["schema"].int == 2 && liveExport["client"]["live_at_export"].bool == true, "Qualified export schema")
        check(retainedExport["client"]["live_at_export"].bool == false && retainedExport["client"]["receipt_age_ms"].double == 1000,
              "Disconnected export explicitly revokes freshness")
        check(retainedExport["session"] == .object(stream), "Export preserves original host evidence separately")
        check(running.exportRecord(host: endpoint.host, connected: true, history: [], at: 20)["client"]["live_at_export"].bool == false,
              "Stale connected export is not live")
        stream["state"] = .string("stopped")
        let stopped = try RemoteSessionStatus(.object(stream), service: presentationService, received: 10)
        check(stopped.presentation(connected: false, at: 10).tone == .neutral && stopped.presentation(connected: false).detail.contains("Stop confirmed"), "Confirmed stop stays confirmed after disconnect")
        stream["state"] = .string("failed")
        let failed = try RemoteSessionStatus(.object(stream), service: presentationService, received: 10)
        check(failed.presentation(connected: false).tone == .failure, "Failure is distinct from a normal stop")
        stream["state"] = .string("starting"); stream["sequence"] = .integer(0)
        let starting = try RemoteSessionStatus(.object(stream), service: presentationService, received: 10)
        check(starting.presentation(connected: true).title == "Starting", "No-sample startup is not labeled retained live data")
        print("PASS session capability gate, I/O isolation, TX session binding, review heartbeats, confirmed stop and replacement rejection")
        monitor.disconnect()
        capable["capabilities"] = .array([.string("UART"), .string("Fused IMU"), .string("LEDs")])
        capable["board_profile"] = .integer(1)
        var automaticStream: [String: RemoteJSON] = [:]
        mock.responder = { request in
            switch request["op"].string {
            case "snapshot": return ok(.object(capable))
            case "monitor":
                if request["action"].string == "leds" { return ok(.object(["page": .string("leds"), "leds": .array([])])) }
                automaticStream = ["id": .string(UUID().uuidString), "service": request["service"],
                    "kind": .string(String(request["action"].string!.dropFirst(8))), "state": .string("running"),
                    "sequence": .integer(1), "elapsed_seconds": .integer(1), "age_ms": .integer(0)]
                return ok(.object(["page": .string("session"), "session": .object(automaticStream)]))
            case "session-stop":
                automaticStream["state"] = .string("stopped"); automaticStream["age_ms"] = .null
                return ok(.object(["session": .object(automaticStream)]))
            case "session-read": return ok(.object(["session": .object(automaticStream)]))
            default: return .object(["protocol": .integer(1), "ok": .bool(false), "error": .string("Unexpected fixture operation")])
            }
        }
        await monitor.connect()
        let automaticBegin = mock.operations.count
        monitor.setWorkspace(.gnss); await monitor.tick()
        check(monitor.ownsAutomaticSession && monitor.hardwareSession?.kind == .gnss, "Opening GNSS automatically starts monitoring")
        check(!mock.operations.dropFirst(automaticBegin).contains("apply") && !mock.operations.dropFirst(automaticBegin).contains("prepare"), "Routine monitoring has no client confirmation handshake")
        await monitor.pauseMonitoringForEditor()
        check(!monitor.sessionActive && monitor.beginEditor(for: .led), "Editing pauses automatic monitoring")
        await monitor.cancelEditor(); await monitor.tick()
        check(monitor.ownsAutomaticSession && monitor.hardwareSession?.kind == .gnss, "Canceling a configuration editor resumes page monitoring")
        monitor.setWorkspace(.atomic); await monitor.tick()
        check(monitor.ownsAutomaticSession && monitor.hardwareSession?.kind == .atomic && mock.operations.contains("session-stop"), "Page switch stops old session before starting another")
        await monitor.stopSession()
        let stoppedCount = mock.operations.filter { $0 == "monitor" }.count
        await monitor.tick(); await monitor.tick()
        check(mock.operations.filter { $0 == "monitor" }.count == stoppedCount, "Explicit stop is respected, no automatic restart")
        monitor.setWorkspace(.motion); await monitor.tick()
        check(monitor.hardwareSession?.kind == .motion && monitor.ownsAutomaticSession, "New page can resume automatic monitoring")
        monitor.setWorkspace(.leds); await monitor.tick()
        check(!monitor.sessionActive && monitor.records["leds"] != nil, "LED page stops live acquisition and reads status")
        await monitor.performMonitoring(.liveSerial, args: ["0", "115200"])
        monitor.setWorkspace(.gnss); await monitor.tick()
        check(monitor.sessionActive && !monitor.ownsAutomaticSession && monitor.hardwareSession?.kind == .serial, "Navigation preserves manually opened serial console")
        let deniedCount = mock.operations.count
        await monitor.performMonitoring(.led, args: ["0", "0", "0", "0", "16"])
        check(mock.operations.count == deniedCount, "Setter cannot use routine monitoring path")
        await monitor.stopSession()
        mock.responder = { request in
            request["op"].string == "monitor" ? .object(["protocol": .integer(1), "ok": .bool(false), "error": .string("Fixture I/O unavailable")]) : ok(.object(capable))
        }
        monitor.setWorkspace(.motion); await monitor.tick()
        let failedMonitoringCount = mock.operations.filter { $0 == "monitor" }.count
        await monitor.tick(); await monitor.tick()
        check(mock.operations.filter { $0 == "monitor" }.count == failedMonitoringCount && !monitor.sessionActive, "Failed automatic acquisition never loops or retries")
        monitor.disconnect()
        print("PASS seamless connection, automatic workspace ownership, explicit stop, manual serial preservation and setter denial")
        capable["platform"] = .string("windows")
        capable["actions"] = .array([.string("source")])
        capable["features"] = .array([])
        mock.responder = { _ in ok(.object(capable)) }
        await monitor.connect()
        check(!monitor.supportsProfiles, "Windows helper without native profiles disables capture")
        let beforeProfile = mock.operations.count
        await monitor.captureProfile()
        check(mock.operations.count == beforeProfile, "Unsupported profile capture sent an operation")
        monitor.disconnect()
        print("PASS host-specific profile capture capability gate")
        monitor.bridge = RemoteEndpoint.windowsIMU
        var gps = snapshot().fields
        gps["platform"] = .string("windows")
        gps["features"] = .array([.string("workspaces-v1"), .string("gnss-sky-v1")])
        gps["board_profile"] = .integer(4)
        gps["capabilities"] = .array([.string("GNSS")])
        mock.responder = { _ in ok(.object(gps)) }
        await monitor.connect()
        monitor.setSection("gnss")
        check(monitor.canReadSky && !monitor.skyRunning && !monitor.controlsEnabled, "Sky map waits for a verified GNSS page in read-only mode")
        var denySky = false
        mock.responder = { request in
            if request["op"].string == "snapshot" { return ok(.object(gps)) }
            if denySky && request["workspace"].string == "gnss-sky" {
                return .object(["protocol": .integer(1), "ok": .bool(false), "error": .string("Clock discipline busy")])
            }
            return ok(.object(["workspace": request["workspace"], "service": request["service"],
                        "cap": .object(["BoardProfile": .integer(4)]),
                        "sky": .object(["port": .integer(0), "epoch": .integer(1000), "satellites": .array([])])]))
        }
        monitor.setWorkspace(.gnss)
        await monitor.tick()
        check(monitor.skyRunning && monitor.skyRecord?.value["epoch"].int == 1000 &&
              mock.lastRequest?["workspace"].string == "gnss-sky", "GNSS auto-starts the sky map without controls")
        monitor.pauseSky()
        check(!monitor.skyRunning && monitor.skyRecord != nil, "Pause retains the last report")
        let pausedCount = mock.operations.count
        monitor.setSection("gnss")
        await monitor.readSection()
        check(!monitor.skyRunning && mock.operations.count == pausedCount + 1 &&
              mock.lastRequest?["workspace"].string == "gnss", "Refreshing GNSS respects Pause")
        await monitor.startSky()
        check(!monitor.skyError.isEmpty, "Duplicate receiver report is not fresh")
        monitor.setSection("timing")
        check(!monitor.skyRunning && monitor.skyRecord == nil && !monitor.canReadSky, "Leaving GNSS clears the report")
        await monitor.readSection()
        check(mock.lastRequest?["workspace"].string == "timing", "Other pages never request a map")
        monitor.setSection("gnss")
        await monitor.tick()
        check(monitor.skyRunning && monitor.skyRecord != nil, "Reopening GNSS restarts the map")
        monitor.pauseSky()
        monitor.setSection("uart")
        monitor.setSection("gnss")
        denySky = true
        await monitor.tick()
        check(!monitor.skyRunning && monitor.skyError.contains("discipline"), "Host refusal stops automatic reading")
        await monitor.readSection()
        check(mock.lastRequest?["workspace"].string == "gnss", "No automatic retries after refusal")
        denySky = false
        monitor.setSection(nil)
        monitor.setSection("gnss")
        mock.delay = 0.12
        let inFlightSky = Task { await monitor.readSection() }
        for _ in 0..<100 {
            if mock.lastRequest?["workspace"].string == "gnss-sky" { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        check(monitor.skyRunning && monitor.busy, "Automatic report request in flight")
        monitor.setSection(nil)
        await inFlightSky.value
        check(!monitor.skyRunning && monitor.skyRecord == nil, "Late satellite report ignored after leaving GNSS")
        monitor.disconnect()
        mock.delay = 0
        gps["features"] = .array([.string("workspaces-v1")])
        monitor.setSection("gnss")
        await monitor.connect()
        await monitor.tick()
        check(!monitor.canReadSky && !monitor.skyRunning && mock.lastRequest?["workspace"].string == "gnss",
              "Legacy bridges receive only the ordinary page request")
        monitor.disconnect()
        print("PASS read-only sky map auto-start, pause, re-entry, refusal, late reply isolation and legacy bridge")
        print("All remote desktop tests passed.")
    }
}
