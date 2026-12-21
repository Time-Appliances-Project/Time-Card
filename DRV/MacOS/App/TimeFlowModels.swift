/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

/// One driver cross-timestamp, never a comparison against the viewing laptop.
struct TimeFlowCrossTimestamp: Equatable, Codable, Sendable {
    let cardSeconds: UInt64
    let cardNanoseconds: UInt32
    let systemBefore: UInt64
    let systemAfter: UInt64

    init?(cardSeconds: UInt64?, cardNanoseconds: UInt32?, systemBefore: UInt64?, systemAfter: UInt64?) {
        guard let cardSeconds, let cardNanoseconds, cardNanoseconds < 1_000_000_000,
              let systemBefore, let systemAfter, systemBefore > 0, systemAfter >= systemBefore,
              systemAfter - systemBefore <= 1_000_000_000 else { return nil }
        let (secondsNS, overflow) = cardSeconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflow, !secondsNS.addingReportingOverflow(UInt64(cardNanoseconds)).overflow else { return nil }
        self.cardSeconds = cardSeconds; self.cardNanoseconds = cardNanoseconds
        self.systemBefore = systemBefore; self.systemAfter = systemAfter
    }

    var midpoint: UInt64 { systemBefore + (systemAfter - systemBefore) / 2 }
    var windowNS: UInt64 { systemAfter - systemBefore }
    var rawDifferenceSeconds: Double {
        let card = cardSeconds * 1_000_000_000 + UInt64(cardNanoseconds)
        // Subtract integers first, preserving subsecond information at Unix epochs.
        return card >= midpoint ? Double(card - midpoint) / 1e9 : -Double(midpoint - card) / 1e9
    }
    var hostDate: Date { Date(timeIntervalSince1970: Double(midpoint) / 1e9) }
}

struct TimeFlowPoint: Identifiable {
    var id: Date { date }
    let date: Date
    let differenceSeconds: Double
}

struct TimeFlowHistory {
    private(set) var points: [TimeFlowPoint] = []
    private var identity: String?
    private var lastReceipt: Date?

    mutating func append(_ sample: TimeFlowCrossTimestamp?, identity: String?, received: Date?) {
        if self.identity != identity { points = []; lastReceipt = nil; self.identity = identity }
        guard identity != nil, let received, received != lastReceipt else { return }
        lastReceipt = received
        guard let sample else { return }
        points.append(.init(date: received, differenceSeconds: sample.rawDifferenceSeconds))
        if points.count > 180 { points.removeFirst(points.count - 180) }
    }
}

enum TimeFlowFreshness {
    static func isFresh(connected: Bool, receivedUptime: Double?, now: Double) -> Bool {
        guard connected, let receivedUptime else { return false }
        return (0...6).contains(now - receivedUptime)
    }
}
