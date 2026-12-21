/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

struct DynamicsClockObservation: Encodable, Sendable {
    let received: Date
    let cross: TimeFlowCrossTimestamp
    let hostUptimeNanoseconds: UInt64
    private enum CodingKeys: String, CodingKey { case received, cardSeconds, cardNanoseconds, systemBeforeNanoseconds, systemAfterNanoseconds, hostUptimeNanoseconds }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(received, forKey: .received)
        try container.encode(String(cross.cardSeconds), forKey: .cardSeconds)
        try container.encode(cross.cardNanoseconds, forKey: .cardNanoseconds)
        try container.encode(String(cross.systemBefore), forKey: .systemBeforeNanoseconds)
        try container.encode(String(cross.systemAfter), forKey: .systemAfterNanoseconds)
        try container.encode(String(hostUptimeNanoseconds), forKey: .hostUptimeNanoseconds)
    }
}
struct DynamicsEvent: Encodable, Identifiable, Sendable {
    let id = UUID()
    let received: Date
    let message: String
}
struct ClockDynamicsCapture {
    private(set) var identity: String?
    private(set) var sourceKey = ""
    private(set) var observations: [DynamicsClockObservation] = []
    private(set) var events: [DynamicsEvent] = []
    private(set) var revision = 0
    private(set) var blockedReason = "Waiting for clock samples."
    private var restart = false
    private var intervals: [Double] = []

    mutating func reset() { let next = revision + 1; self = .init(); revision = next }
    mutating func ingest(cross: TimeFlowCrossTimestamp?, hostUptime: UInt64?, identity: String?, source: String, received: Date) {
        guard let identity, let cross, let hostUptime, hostUptime > 0 else {
            interrupt("The host must provide paired clocks and a monotonic timestamp. Use Time Flow to inspect available clock readings.", at: received)
            return
        }
        if self.identity != identity {
            reset(); self.identity = identity; note("New clock observation stream.", at: received)
        }
        var boundary = restart ? "Acquisition resumed after unavailable data." : nil
        if !sourceKey.isEmpty && sourceKey != source { boundary = "Selected/active source or sync state changed." }
        if let previous = observations.last, boundary == nil {
            if hostUptime == previous.hostUptimeNanoseconds {
                if cross == previous.cross { return } // Cached response, not another observation.
                interrupt("Repeated monotonic timestamp with changed clock data.", at: received); return
            }
            if hostUptime < previous.hostUptimeNanoseconds { boundary = "Hardware-host monotonic time restarted." }
            else {
                let elapsed = Double(hostUptime - previous.hostUptimeNanoseconds) / 1e9
                let wall = Self.signedDelta(cross.midpoint, previous.cross.midpoint) / 1e9
                if elapsed > 8 { boundary = "Acquisition gap exceeded eight seconds." }
                else if abs(wall - elapsed) > max(0.005, 2 * Double(cross.windowNS + previous.cross.windowNS) / 1e9) {
                    boundary = "System-clock discontinuity or cross-sampling delay detected."
                }
                if boundary == nil, !intervals.isEmpty,
                   abs(elapsed / NonlinearDynamics.median(intervals) - 1) > 0.05 {
                    boundary = "Sampling cadence changed by more than 5%."
                }
                if boundary == nil { intervals.append(elapsed); if intervals.count > 16 { intervals.removeFirst() } }
            }
        }
        if let boundary { observations = []; intervals = []; note(boundary + " Started a new analysis window.", at: received) }
        restart = false; blockedReason = ""; sourceKey = source
        observations.append(.init(received: received, cross: cross, hostUptimeNanoseconds: hostUptime))
        if observations.count > 384 { observations.removeFirst(observations.count - 384) }
        revision += 1
    }
    mutating func interrupt(_ reason: String, at date: Date) {
        if blockedReason != reason { note(reason, at: date); revision += 1 }
        blockedReason = reason; restart = true
    }
    private mutating func note(_ message: String, at date: Date) {
        events.append(.init(received: date, message: message))
        if events.count > 32 { events.removeFirst(events.count - 32) }
    }
    static func signedDelta(_ a: UInt64, _ b: UInt64) -> Double { a >= b ? Double(a - b) : -Double(b - a) }
    var points: [DynamicsPoint] {
        guard let first = observations.first else { return [] }
        let cardBase = first.cross.cardSeconds * 1_000_000_000 + UInt64(first.cross.cardNanoseconds)
        return observations.map { observation in
            let card = observation.cross.cardSeconds * 1_000_000_000 + UInt64(observation.cross.cardNanoseconds)
            return .init(time: Double(observation.hostUptimeNanoseconds - first.hostUptimeNanoseconds) / 1e9,
                         phase: Self.signedDelta(card, cardBase) - Self.signedDelta(observation.cross.midpoint, first.cross.midpoint))
        }
    }
}

struct DynamicsExport: Encodable {
    let schemaVersion = 1
    let exportedAt: Date
    let source: String
    let reference: String
    let hardwareIdentity: String?
    let clockSourceReadback: String?
    let liveAtExport: Bool
    let hardwareChanges = 0
    let rawClockObservations: [DynamicsClockObservation]
    let events: [DynamicsEvent]
    let importedRecord: PhaseRecord?
    let report: DynamicsReport
}
