/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main enum NonlinearDynamicsTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) { if !condition() { fatalError(message) } }
    static func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) < tolerance }
    static func series(_ count: Int = 256, _ f: (Int) -> Double) -> [DynamicsPoint] {
        (0..<count).map { .init(time: Double($0), phase: f($0)) }
    }
    static func cross(_ index: UInt64, phase: UInt64 = 0, step: UInt64 = 0) -> TimeFlowCrossTimestamp {
        let epoch: UInt64 = 1_800_000_000 + index
        return .init(cardSeconds: epoch + 37, cardNanoseconds: UInt32(phase),
                     systemBefore: epoch * 1_000_000_000 + step, systemAfter: epoch * 1_000_000_000 + 100 + step)!
    }
    static func main() throws {
        let linear = NonlinearDynamics.analyze(series { 100 + 2 * Double($0) })
        check(!NonlinearDynamics.analyze([]).summaryAvailable && !NonlinearDynamics.analyze(series(1) { _ in 0 }).summaryAvailable,
              "Missing samples do not display zero statistics")
        check(linear.available && near(linear.drift, 2), "Linear drift is descriptive, no detrending")
        check(!linear.stationarityWarning.isEmpty, "Linear trend cannot masquerade as stationary geometry")
        check(near(linear.higuchi?.dimension ?? 0, 1) && near(linear.higuchi?.rSquared ?? 0, 1), "Higuchi analytic straight-line dimension")
        let periodic = NonlinearDynamics.analyze(series { 50 * sin(2 * .pi * Double($0) / 32) })
        check(periodic.available && periodic.delay > 0 && periodic.states.count == 256 - 2 * periodic.delay, "Periodic delay reconstruction")
        check(periodic.sufficientDimension == 2, "Sine embedded with two coordinates by FNN")
        check(periodic.stationarityWarning.isEmpty, "Stationary periodic fixture")
        check(periodic.ami.allSatisfy { $0.y >= 0 && $0.y.isFinite }, "AMI finite and nonnegative")
        check(periodic.neighbors.allSatisfy { (0...1).contains($0.fraction ?? -1) && $0.pairs >= 24 }, "FNN bounded fractions and real pair counts")
        let transformed = NonlinearDynamics.analyze(series { 1e6 + 150 * sin(2 * .pi * Double($0) / 32) })
        check(transformed.delay == periodic.delay, "Lag selection invariant to offset and scale")
        check(near(transformed.higuchi!.dimension, periodic.higuchi!.dimension, 1e-8), "Higuchi invariant to scaling")
        let constant = NonlinearDynamics.analyze(series { _ in 7 })
        check(!constant.available && constant.recurrence == nil && constant.higuchi == nil, "No invented normalization of constant signal")
        check(!NonlinearDynamics.analyze(series(63) { Double($0) }).available, "Minimum record gate")
        var invalid = series { Double($0) }; invalid[10] = .init(time: 10, phase: .nan)
        check(!NonlinearDynamics.analyze(invalid).available, "Nonfinite points rejected, not filtered")
        invalid[10] = .init(time: 9, phase: 10)
        check(!NonlinearDynamics.analyze(invalid).available, "Duplicate timestamps rejected")
        let irregular = (0..<128).map { DynamicsPoint(time: Double($0) + ($0 >= 50 ? 0.1 : 0), phase: sin(Double($0))) }
        check(!NonlinearDynamics.analyze(irregular).available, "Cadence changes do not get interpolated away")
        let tolerated = (0..<128).map { DynamicsPoint(time: Double($0) + ($0.isMultiple(of: 2) ? 0.01 : 0), phase: sin(Double($0))) }
        check(NonlinearDynamics.analyze(tolerated).available, "Explicit 5% host-cadence gate")
        let huge = NonlinearDynamics.analyze(series(8192) { sin(Double($0)) })
        check(huge.points.count == 384 && huge.points.first?.time == 7808, "Bounded newest raw samples, no decimation")
        let q = NonlinearDynamics.recurrence((0..<12).map { .init(id: $0, x: 0, y: 0, z: 0) }, theiler: 2)
        check(q.eligiblePairs == 90 && q.recurrentPairs == 90 && q.rate == 1, "Eligible recurrence denominator excludes the temporal band")
        check(q.longestDiagonal == 9 && near(q.determinism ?? 0, 88.0 / 90), "Diagonal runs exclude self line and length-one recurrences")
        for i in 0..<12 { for j in 0..<12 where abs(i-j) <= 2 { check(Array(q.matrix[i])[j] == "0", "Temporal neighbors are excluded") } }
        let none = NonlinearDynamics.recurrence([.init(id: 0, x: 0, y: 0, z: 0)], theiler: 2)
        check(none.rate == nil && none.determinism == nil, "No eligible pairs means unavailable, not zero")
        var capture = ClockDynamicsCapture()
        let now = Date()
        func add(_ index: UInt64, _ timestamp: TimeFlowCrossTimestamp? = nil, identity: String = "host/card", source: String = "PPS/locked") {
            capture.ingest(cross: timestamp ?? cross(index, phase: index * 2), hostUptime: (index + 1) * 1_000_000_000,
                           identity: identity, source: source, received: now.addingTimeInterval(Double(index % 3)))
        }
        for i: UInt64 in 0..<100 { add(i) }
        check(capture.points.count == 100 && near(capture.points.last!.time, 99) && near(capture.points.last!.phase, 198),
              "Host monotonic intervals and integer-relative phase, independent of network receipt jitter")
        let revision = capture.revision; add(99)
        check(capture.points.count == 100 && capture.revision == revision, "Cached samples ignored")
        add(100, source: "IRIG/locked")
        check(capture.points.count == 1 && capture.events.last!.message.contains("source"), "Reference transition starts a new window")
        add(120, source: "IRIG/locked")
        check(capture.points.count == 1 && capture.events.last!.message.contains("gap"), "Gap starts a new window")
        add(121, cross(121, step: 50_000_000), source: "IRIG/locked")
        check(capture.points.count == 1 && capture.events.last!.message.contains("discontinuity"), "System-clock step starts a new window")
        capture.ingest(cross: cross(122), hostUptime: nil, identity: "host/card", source: "IRIG/locked", received: now)
        check(!capture.blockedReason.isEmpty && capture.points.count == 1, "Older helper cannot invent cadence; historical samples retained")
        add(123, source: "IRIG/locked")
        check(capture.points.count == 1 && capture.blockedReason.isEmpty, "Resume never bridges invalid data")
        add(124, identity: "host/card2")
        check(capture.points.count == 1 && capture.identity == "host/card2", "Card identity change cannot reuse old data")
        let oldRevision = capture.revision; capture.reset()
        check(capture.revision > oldRevision && capture.points.isEmpty, "Reset invalidates pending analysis keys")
        capture.ingest(cross: cross(0), hostUptime: 1_000_000_000, identity: "cadence", source: "PPS", received: now)
        capture.ingest(cross: cross(2), hostUptime: 3_000_000_000, identity: "cadence", source: "PPS", received: now)
        // Change both wall and monotonic elapsed time together to isolate cadence.
        capture.ingest(cross: cross(4, step: 500_000_000), hostUptime: 5_500_000_000, identity: "cadence", source: "PPS", received: now)
        check(capture.points.count == 1 && capture.events.last!.message.contains("cadence"), "Cadence transition is an explicit boundary, not hidden resampling")
        capture.reset()
        for i: UInt64 in 0..<500 { add(i) }
        check(capture.points.count == 384 && capture.observations.count == 384, "Live capture bounded")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let wire = try JSONSerialization.jsonObject(with: encoder.encode(capture.observations[0])) as! [String: Any]
        check(wire["systemBeforeNanoseconds"] is String && wire["hostUptimeNanoseconds"] is String, "Export retains exact 64-bit timestamps as decimal strings")
        let report = NonlinearDynamics.analyze(capture.points)
        let exported = DynamicsExport(exportedAt: now, source: "fixture", reference: "fixture, not UTC", hardwareIdentity: capture.identity,
             clockSourceReadback: capture.sourceKey, liveAtExport: false, rawClockObservations: capture.observations,
             events: capture.events, importedRecord: nil, report: report)
        let object = try JSONSerialization.jsonObject(with: encoder.encode(exported)) as! [String: Any]
        check(object["hardwareChanges"] as? Int == 0 && object["liveAtExport"] as? Bool == false, "Report preserves no-write and historical provenance")
        print("PASS nonlinear dynamics: analytic Higuchi/FNN, normalization, recurrence denominators/lines, data/cadence gates, bounds, host-monotonic capture, source/gap/clock-step boundaries, exact export provenance")
    }
}
