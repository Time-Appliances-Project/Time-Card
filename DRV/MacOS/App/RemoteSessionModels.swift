/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Darwin

enum RemoteSessionClock {
    static func now() -> Double {
        var scale = mach_timebase_info_data_t(); mach_timebase_info(&scale)
        return Double(mach_continuous_time()) * Double(scale.numer) / Double(scale.denom) / 1_000_000_000
    }
}
enum RemoteSessionKind: String, Codable, CaseIterable, Sendable {
    case gnss, serial, atomic, motion
    var title: String {
        switch self { case .gnss: "Live GNSS"; case .serial: "Serial console"; case .atomic: "Live SA53"; case .motion: "Live IMU" }
    }
    var freshnessSeconds: Double { self == .atomic ? 25 : 3 }
}
struct RemoteSessionSpec: Equatable, Sendable {
    let kind: RemoteSessionKind
    let port: UInt32
    let baud: UInt32
    let poll: Bool
    init(action: String, args: [String]) throws {
        guard action.hasPrefix("session-"), let kind = RemoteSessionKind(rawValue: String(action.dropFirst(8))) else {
            throw RemoteConnectionError.invalid("Unknown remote session kind.")
        }
        self.kind = kind
        if kind == .gnss || kind == .serial {
            guard args.count == (kind == .gnss ? 3 : 2), let port = UInt32(args[0]),
                  port <= (kind == .gnss ? 1 : 3), let baud = UInt32(args[1]),
                  [9_600, 19_200, 38_400, 57_600, 115_200, 230_400].contains(baud),
                  kind != .gnss || ["0", "1"].contains(args[2]) else {
                throw RemoteConnectionError.invalid("Choose a valid card UART, supported baud, and GNSS poll flag 0 or 1.")
            }
            self.port = port; self.baud = baud; poll = kind == .gnss && args[2] == "1"
        } else {
            guard args.isEmpty else { throw RemoteConnectionError.invalid("This session takes no parameters.") }
            port = kind == .atomic ? 2 : 0; baud = kind == .atomic ? 57_600 : 0; poll = false
        }
    }
    var summary: String {
        switch kind {
        case .gnss: "Start live GNSS on UART \(port) at \(baud) baud, \(poll ? "read-only UBX polls" : "passive receive")"
        case .serial: "Open persistent UART \(port) at \(baud) baud (8N1)"
        case .atomic: "Start SA53 telemetry on UART 2 at 57,600 baud"
        case .motion: "Start IMU reports and continuous low-rate acquisition"
        }
    }
    static func transmitBytes(_ text: String) throws -> [UInt8] {
        let compact = text.filter { !$0.isWhitespace }
        guard !compact.isEmpty, compact.utf8.count <= 512, compact.utf8.count % 2 == 0,
              compact.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw RemoteConnectionError.invalid("Enter 1 to 256 complete hexadecimal bytes. No text commands are inferred.")
        }
        let chars = Array(compact.utf8)
        return stride(from: 0, to: chars.count, by: 2).map { UInt8(String(decoding: chars[$0..<$0+2], as: UTF8.self), radix: 16)! }
    }
}

struct RemoteSessionStatus: Equatable, Sendable {
    let id: String, service: String
    let kind: RemoteSessionKind
    let state: String
    let sequence: Int64
    let ageSeconds: Double?
    let elapsedSeconds: Double
    let receivedUptime: Double
    let value: RemoteJSON
    var active: Bool { ["starting", "running", "stopping"].contains(state) }
    init(_ value: RemoteJSON, service: String, received: Double = ProcessInfo.processInfo.systemUptime) throws {
        guard let id = value["id"].string, UUID(uuidString: id) != nil, value["service"].string == service,
              let rawKind = value["kind"].string, let kind = RemoteSessionKind(rawValue: rawKind),
              let state = value["state"].string, ["starting", "running", "stopping", "stopped", "failed"].contains(state),
              case .integer(let sequence) = value["sequence"], sequence >= 0,
              let elapsed = value["elapsed_seconds"].double, elapsed.isFinite, elapsed >= 0,
              value["age_ms"] == .null || (value["age_ms"].double.map { $0.isFinite && $0 >= 0 } == true),
              received.isFinite else { throw RemoteConnectionError.invalid("Malformed or mismatched remote session state.") }
        self.id = id; self.service = service; self.kind = kind; self.state = state
        self.sequence = sequence; elapsedSeconds = elapsed; ageSeconds = value["age_ms"].double.map { $0 / 1_000 }
        receivedUptime = received; self.value = value
    }
    func fresh(at now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard state == "running", sequence > 0, let ageSeconds, now >= receivedUptime else { return false }
        return now - receivedUptime <= 4 && ageSeconds + now - receivedUptime <= kind.freshnessSeconds
    }
    func presentation(connected: Bool, at now: Double = ProcessInfo.processInfo.systemUptime) -> RemoteSessionPresentation {
        if state == "failed" { return .init(title: "Failed", detail: value["message"].display, tone: .failure) }
        if state == "stopped" { return .init(title: "Stopped", detail: "Stop confirmed by the hardware host. Retained data is historical.", tone: .neutral) }
        if !connected { return .init(title: "Disconnected", detail: "Retained data only. Remote cleanup has not been confirmed; reconnect explicitly before relying on hardware state.", tone: .attention) }
        if fresh(at: now) { return .init(title: "Live", detail: "Fresh host acquisition · Sample \(sequence)", tone: .live) }
        if state == "stopping" { return .init(title: "Stopping", detail: "Waiting for the hardware host to confirm cleanup. Retained values are not live.", tone: .attention) }
        if sequence == 0 { return .init(title: "Starting", detail: "Waiting for the first hardware sample. No live measurements yet.", tone: .neutral) }
        return .init(title: "Awaiting fresh data", detail: "The session is connected, but retained measurements are no longer fresh.", tone: .attention)
    }
    func exportRecord(host: String, connected: Bool, history: [RemoteJSON],
                      at now: Double = ProcessInfo.processInfo.systemUptime, exportedAt: Date = .now) -> RemoteJSON {
        let status = presentation(connected: connected, at: now)
        let receiptAge: RemoteJSON = now.isFinite && now >= receivedUptime ? .number((now - receivedUptime) * 1_000) : .null
        return .object(["schema": .integer(2), "host": .string(host), "session": value, "history": .array(history),
            "exported_at": .string(ISO8601DateFormatter().string(from: exportedAt)),
            "client": .object(["connected": .bool(connected), "live_at_export": .bool(connected && fresh(at: now)),
                "receipt_age_ms": receiptAge, "status": .string(status.title), "detail": .string(status.detail)]),
            "qualification": .string("The session object is the last host response, not a current measurement after disconnect. Consult client.live_at_export and independent per-field validity. Host acquisition elapsed time only; no PHC epoch or SSH precision guarantee.")])
    }
}

struct RemoteSessionPresentation: Equatable {
    enum Tone { case live, neutral, attention, failure }
    let title: String
    let detail: String
    let tone: Tone
}

// Server history is bounded and monotonically sequenced. The client merges by
// sequence, preserving dropped-display-update gaps rather than filling zeros.
struct RemoteSessionHistory {
    private(set) var samples: [RemoteJSON] = []
    private(set) var lastSequence: Int64 = -1
    var capacity = 240
    mutating func ingest(_ incoming: [RemoteJSON]) {
        for sample in incoming {
            guard case .integer(let sequence) = sample["sequence"], sequence > lastSequence,
                  let elapsed = sample["elapsed_seconds"].double, elapsed.isFinite, elapsed >= 0 else { continue }
            lastSequence = sequence; samples.append(sample)
        }
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }
}
