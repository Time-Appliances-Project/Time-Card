/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Darwin

private final class FixtureHardware: RemoteUARTSessionIO, @unchecked Sendable {
    let lock = NSLock()
    var bursts = 0, faults: UInt32 = 0, failTX = false, failStop = false
    private(set) var sent: [[UInt8]] = [], modes: [UInt32] = []
    var rx: [UInt8] = []
    var replyToSatellitePoll = false
    var partialPoll = false
    var pollReplies: [UInt16: [UInt8]] = [:]
    private var queuedReplies: [[UInt8]] = []
    var atomicReads = 0
    func read() throws -> TimeCardUARTReadResult {
        lock.lock(); defer { lock.unlock() }
        let bytes = !queuedReplies.isEmpty ? queuedReplies.removeFirst() : bursts > 0 ? (rx.isEmpty ? Array(repeating: UInt8(65), count: 256) : rx) : []
        if bytes.isEmpty { Thread.sleep(forTimeInterval: 0.001) } // Model the native bounded idle read.
        bursts = max(0, bursts - 1)
        return .init(port: .gnss, timeoutMilliseconds: 2, lineStatus: faults, data: bytes)
    }
    func poll(_ bytes: [UInt8]) throws -> Int {
        let sent = try sendReviewed(bytes)
        lock.lock(); defer { lock.unlock() }
        if partialPoll { return max(0, sent - 1) }
        if bytes.count >= 4, let reply = pollReplies[UInt16(bytes[2]) << 8 | UInt16(bytes[3])] { queuedReplies.append(reply) }
        if replyToSatellitePoll && bytes.count >= 4 && bytes[2] == 1 && bytes[3] == 0x35 { bursts += 1 }
        return sent
    }
    func sendReviewed(_ bytes: [UInt8]) throws -> Int {
        lock.lock(); defer { lock.unlock() }; sent.append(bytes)
        if failTX { throw TerminalError.invalid("Fixture partial TX: one byte sent") }
        return bytes.count
    }
    var sendCount: Int { lock.lock(); defer { lock.unlock() }; return sent.count }
    var recordedModes: [UInt32] { lock.lock(); defer { lock.unlock() }; return modes }
    var backend: RemoteSessionHardware {
        .init(uart: { _, _, body in try body(self) }, atomic: { cancelled in
            self.lock.lock(); self.atomicReads += 1; self.lock.unlock()
            guard !cancelled() else { throw TerminalError.invalid("Cancelled") }
            return .init(capturedAt: Date(), serviceID: 1, values: ["device?": "SA53", "PpsInDetected": "0", "Phase": "123"], warnings: [])
        }, motion: { mode in
            self.lock.lock(); self.modes.append(mode); let fail = self.failStop; self.lock.unlock()
            if mode == 2 && fail { throw TerminalError.invalid("Fixture mux restore failed") }
            var bytes = Array(repeating: UInt8(0), count: 144)
            bytes[0] = 144; bytes[4] = 0x17; bytes[5] = 4; bytes[8] = 6
            bytes[32] = 7; bytes[36] = 1; bytes[61] = 64; bytes[77] = 1
            return try MotionSample(bytes: bytes)
        })
    }
}

@main enum RemoteSessionTests {
    static func check(_ value: @autoclosure () throws -> Bool, _ why: String) { if (try? value()) != true { fatalError(why) } }
    static func rejects(_ why: String, _ block: () throws -> Void) { do { try block(); fatalError("Accepted: " + why) } catch {} }
    static func wait(_ why: String, seconds: Double = 3, _ predicate: () -> Bool) {
        let deadline = RemoteSessionClock.now() + seconds
        while !predicate() && RemoteSessionClock.now() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        check(predicate(), why)
    }
    static func json(_ object: [String: Any]) throws -> RemoteJSON {
        try JSONDecoder().decode(RemoteJSON.self, from: JSONSerialization.data(withJSONObject: object))
    }
    static func child(_ args: [String], input: Pipe? = nil, output: Pipe? = nil) throws -> Process {
        let p = Process(); p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        p.arguments = args; p.standardInput = input ?? Pipe(); p.standardOutput = output ?? Pipe()
        try p.run(); return p
    }
    static func probe(_ id: UInt64) throws -> Bool {
        let p = try child(["--lease-probe", String(id)]); p.waitUntilExit(); return p.terminationStatus == 0
    }
    static func main() throws {
        if CommandLine.arguments.count == 3 {
            let service = UInt64(CommandLine.arguments[2])!
            do {
                let lease = try TimeCardIOLease.acquire(service: service)
                if CommandLine.arguments[1] == "--lease-hold" {
                    FileHandle.standardOutput.write(Data([1])); _ = readLine()
                }
                lease.release(); exit(0)
            } catch { exit(2) }
        }
        for (action, args) in [("session-gnss", ["0", "115200", "1"]), ("session-serial", ["3", "9600"]), ("session-atomic", []), ("session-motion", [])] {
            _ = try RemoteSessionSpec(action: action, args: args)
        }
        for (action, args) in [("session-gnss", ["2", "115200", "1"]), ("session-gnss", ["0", "115200"]), ("session-gnss", ["0", "115200", "true"]), ("session-serial", ["0", "12345"]), ("session-motion", ["1"]), ("session-other", [])] {
            rejects("session specification") { _ = try RemoteSessionSpec(action: action, args: args) }
        }
        check(try RemoteSessionSpec.transmitBytes("b5 62\n0A 04") == [0xb5, 0x62, 10, 4], "Exact hex bytes")
        check(try RemoteSessionSpec.transmitBytes(String(repeating: "aa ", count: 256)).count == 256, "Maximum hex bytes")
        for hex in ["", "a", "0x01", "gg", String(repeating: "aa", count: 257)] { rejects("invalid hex") { _ = try RemoteSessionSpec.transmitBytes(hex) } }
        let sessionID = UUID().uuidString
        for action in RemoteAction.allCases {
            let request = TerminalRequest(op: "monitor", service: "1", action: action.rawValue,
                                          args: action.fields.map(\.example))
            if action.isRoutineMonitoring { try TerminalBridge.validateMonitoring(request) }
            else { rejects("Setter through monitoring: " + action.rawValue) { try TerminalBridge.validateMonitoring(request) } }
        }
        var invalidMonitoring = TerminalRequest(op: "monitor", service: "1", action: "leds", args: [])
        invalidMonitoring.token = "injected"
        rejects("Injected review token") { try TerminalBridge.validateMonitoring(invalidMonitoring) }
        invalidMonitoring.token = nil; invalidMonitoring.service = nil
        rejects("Implicit monitoring target") { try TerminalBridge.validateMonitoring(invalidMonitoring) }
        invalidMonitoring.service = "1"; invalidMonitoring.action = "serial-send"
        rejects("Raw TX through monitoring") { try TerminalBridge.validateMonitoring(invalidMonitoring) }
        var state: [String: RemoteJSON] = ["id": .string(sessionID), "service": .string("1"), "kind": .string("gnss"), "state": .string("running"),
            "sequence": .integer(1), "elapsed_seconds": .number(1), "age_ms": .integer(100)]
        let status = try RemoteSessionStatus(.object(state), service: "1", received: 10)
        check(status.fresh(at: 11) && !status.fresh(at: 14) && !status.fresh(at: 9), "Host and receipt freshness")
        rejects("wrong service") { _ = try RemoteSessionStatus(.object(state), service: "2") }
        state["state"] = .string("stopped")
        check(!(try RemoteSessionStatus(.object(state), service: "1", received: 10)).fresh(at: 10), "Stopped never live")
        for (key, bad) in [("id", RemoteJSON.string("bad")), ("age_ms", .integer(-1)), ("sequence", .integer(-1)), ("state", .string("ready")), ("elapsed_seconds", .number(.infinity))] {
            var invalid = state; invalid[key] = bad
            rejects("malformed session envelope") { _ = try RemoteSessionStatus(.object(invalid), service: "1") }
        }
        var history = RemoteSessionHistory()
        let samples: [RemoteJSON] = (0..<300).map { .object(["sequence": .integer(Int64($0)), "elapsed_seconds": .integer(Int64($0))]) }
        history.ingest(samples); history.ingest(samples)
        check(history.samples.count == 240 && history.lastSequence == 299, "Bounded deduplicated monotonic history")
        print("PASS session specifications, hex validation, identity, freshness and bounded history")

        let service = UInt64.max - UInt64(arc4random())
        let lockPath = "/var/tmp/timecard-control-\(geteuid())/card-\(service).lock"
        defer { try? FileManager.default.removeItem(atPath: lockPath) }
        let lease1 = try TimeCardIOLease.acquire(service: service), lease2 = try TimeCardIOLease.acquire(service: service)
        check(try !probe(service), "Cross-process lease denial")
        lease1.release(); check(try !probe(service), "Reference-counted nested lease")
        lease2.release(); check(try probe(service), "Release permits other process")
        let input = Pipe(), output = Pipe(), holder = try child(["--lease-hold", String(service)], input: input, output: output)
        check(output.fileHandleForReading.readData(ofLength: 1) == Data([1]), "Child lease acquired")
        check(TimeCardIOLease.externallyBusy(service: service), "Automatic monitoring sees external owner")
        kill(holder.processIdentifier, SIGKILL); holder.waitUntilExit()
        check(try probe(service), "OS releases lease on process death")
        chmod(lockPath, 0o644)
        rejects("unsafe permissions") { _ = try TimeCardIOLease.acquire(service: service) }
        chmod(lockPath, 0o600)
        try FileManager.default.removeItem(atPath: lockPath)
        try FileManager.default.createSymbolicLink(atPath: lockPath, withDestinationPath: "/dev/null")
        rejects("symlink lease") { _ = try TimeCardIOLease.acquire(service: service) }
        try FileManager.default.removeItem(atPath: lockPath)
        print("PASS cross-process ownership, reentrancy, release, crash cleanup, mode and symlink protections")

        let descriptor = TimeCardServiceDescriptor(id: service)
        func start(_ kind: String, _ args: [String] = [], _ fixture: FixtureHardware, timeout: Double = 20) throws -> RemoteHardwareSession {
            try .init(descriptor: descriptor, spec: .init(action: "session-" + kind, args: args), hardware: fixture.backend, heartbeatTimeout: timeout)
        }
        let serialIO = FixtureHardware(); serialIO.bursts = 400
        let serial = try start("serial", ["0", "115200"], serialIO)
        wait("Serial live") { serial.read()["state"] as? String == "running" }
        check(try !probe(service), "Persistent worker owns card")
        _ = try serial.transmit([1, 2, 3], session: serial.id)
        rejects("wrong TX session") { _ = try serial.transmit([4], session: UUID().uuidString) }
        rejects("empty TX") { _ = try serial.transmit([], session: serial.id) }
        check(serialIO.sendCount == 1, "Reviewed TX sent once, rejected TX never sent")
        wait("Bounded RX populated") { (serial.read()["dropped_event_bytes"] as? Int ?? 0) > 0 }
        let snapshot = serial.read(), events = snapshot["events"] as! [[String: Any]]
        check(events.count <= 128 && events.reduce(0, { $0 + ($1["bytes"] as! Int) }) <= 32_768, "Bounded RX ring")
        serial.stop(wait: true)
        check(serial.read()["state"] as? String == "stopped" && serial.read()["age_ms"] is NSNull, "Stop revokes freshness")
        check(try probe(service), "Stop releases I/O")
        rejects("stopped TX") { _ = try serial.transmit([1], session: serial.id) }

        let failedIO = FixtureHardware(); failedIO.failTX = true
        let failedTX = try start("serial", ["0", "115200"], failedIO)
        wait("TX fixture running") { failedTX.read()["state"] as? String == "running" }
        rejects("partial TX") { _ = try failedTX.transmit([1, 2], session: failedTX.id) }
        wait("Partial TX terminates acquisition") { !failedTX.active }
        check(failedIO.sendCount == 1 && failedTX.read()["state"] as? String == "failed", "Partial TX not retried")
        failedTX.stop(wait: true)
        let expireIO = FixtureHardware(), expired = try start("motion", [], expireIO, timeout: 0.15)
        wait("Lost heartbeat expires without requests") { !expired.active }
        expired.stop(wait: true)
        check(expireIO.recordedModes.first == 1 && expireIO.recordedModes.last == 2, "Expiry stops IMU reports")
        check(expired.read()["message"] as? String == "Session expired: client heartbeat missing or 24-hour limit reached.", "Late heartbeat cannot resurrect")
        let stopIO = FixtureHardware(); stopIO.failStop = true
        let stopFailure = try start("motion", [], stopIO)
        wait("IMU started") { stopIO.recordedModes.contains(1) }
        stopFailure.stop(wait: true)
        check(stopFailure.read()["state"] as? String == "failed", "IMU cleanup failure remains visible")
        check(try probe(service), "Cleanup failure still releases process lease")
        let duplicateIO = FixtureHardware(), duplicate = try start("motion", [], duplicateIO)
        wait("IMU publishes first report") { duplicate.read()["sequence"] as? Int64 == 1 }
        wait("Repeated IMU report becomes stale", seconds: 5) {
            guard let value = try? json(duplicate.read()), let status = try? RemoteSessionStatus(value, service: String(service)) else { return false }
            return !status.fresh()
        }
        check(duplicate.read()["sequence"] as? Int64 == 1, "Duplicate reports never fill history or refresh sample age")
        duplicate.stop(wait: true)
        let atomicIO = FixtureHardware(), atomic = try start("atomic", [], atomicIO)
        wait("Atomic telemetry cached") { atomic.read()["sequence"] as? Int64 == 1 }
        let atomicJSON = try json(atomic.read())
        check(atomicJSON["data"]["phase_ns"] == .null && atomicJSON["samples"].items.count == 1, "No PPS withholds phase; retains actual host sample")
        atomic.stop(wait: true)
        let gnssIO = FixtureHardware(); gnssIO.bursts = 1; gnssIO.faults = 2
        let gnss = try start("gnss", ["0", "115200", "0"], gnssIO)
        wait("GNSS publishes") { gnss.read()["state"] as? String == "running" }
        let gnssJSON = try json(gnss.read())
        check(gnssJSON["data"]["satellites"].items.isEmpty && (gnssJSON["data"]["uart_errors"].int ?? 0) >= 1 && gnssIO.sendCount == 0, "Faulty passive GNSS never fabricates geometry or sends polls")
        gnss.stop(wait: true)
        let skyIO = FixtureHardware()
        var navsat = Array(repeating: UInt8(0), count: 20)
        navsat[4] = 1; navsat[5] = 1; navsat[9] = 10; navsat[10] = 45
        navsat[11] = 30; navsat[12] = 90; navsat[16] = 12
        skyIO.rx = ReceiverWire.packet(1, 0x35, navsat); skyIO.bursts = 1
        let sky = try start("gnss", ["0", "115200", "0"], skyIO)
        wait("Complete valid NAV-SAT geometry") { (try? json(sky.read())["data"]["satellites"].items.count) == 1 }
        wait("Satellite geometry expires on hardware host", seconds: 5) { (try? json(sky.read())["data"]["satellites"].items.isEmpty) == true }
        sky.stop(wait: true)
        let polledIO = FixtureHardware(); polledIO.rx = ReceiverWire.packet(1, 0x35, navsat)
        polledIO.replyToSatellitePoll = true
        let polled = try start("gnss", ["0", "115200", "1"], polledIO)
        wait("Polled NAV-SAT arrives") { (try? json(polled.read())["data"]["satellites"].items.count) == 1 }
        let continuousUntil = RemoteSessionClock.now() + 4
        while RemoteSessionClock.now() < continuousUntil {
            check(try json(polled.read())["data"]["satellites"].items.count == 1, "Poll cadence refreshes geometry before expiry")
            Thread.sleep(forTimeInterval: 0.1)
        }
        polled.stop(wait: true)
        let partialIO = FixtureHardware(); partialIO.partialPoll = true
        let partial = try start("gnss", ["0", "115200", "1"], partialIO)
        wait("Partial GNSS poll fails closed") { partial.read()["state"] as? String == "failed" }
        partial.stop(wait: true)
        check(partialIO.sendCount == 1 && !partial.active, "Partial query is not retried")
        let metadataIO = FixtureHardware()
        func padded(_ text: String, _ count: Int) -> [UInt8] { Array(text.utf8) + Array(repeating: 0, count: count - text.utf8.count) }
        let version = padded("EXT CORE 1.00", 30) + padded("00190000", 10)
            + padded("PROTVER=29.20", 30) + padded("MOD=ZED-F9T", 30)
        var config: [UInt8] = [1, 0, 0, 0]
        for (key, value) in zip(ReceiverWire.surveyKeys, [UInt32(1), 1200, 90000]) {
            config += (0..<4).map { UInt8(truncatingIfNeeded: key >> ($0 * 8)) }
            config += (0..<(key == 0x20030001 ? 1 : 4)).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        metadataIO.pollReplies = [0x0a04: ReceiverWire.packet(10, 4, version),
            0x068b: ReceiverWire.packet(6, 0x8b, config)]
        let metadata = try start("gnss", ["0", "115200", "1"], metadataIO)
        wait("F9 metadata arrives", seconds: 5) { (try? json(metadata.read())["data"]["survey_minimum_seconds"].int) == 1200 }
        let metadataDeadline = RemoteSessionClock.now() + 36
        while RemoteSessionClock.now() < metadataDeadline {
            let data = try json(metadata.read())["data"]
            check(data["identity"].string != nil && data["survey_minimum_seconds"].int == 1200,
                  "Identity and survey configuration stay available across original 35-second expiry")
            Thread.sleep(forTimeInterval: 0.2)
        }
        metadata.stop(wait: true)
        print("PASS metadata remains continuous across its original expiry without extending stale evidence")
        print("PASS persistent RX/TX, exact session binding, partial-TX failure, bounded storage, worker expiry, IMU cleanup and qualified telemetry")
    }
}
