/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main enum TimeFlowTests {
    static func check(_ value: @autoclosure () -> Bool, _ reason: String) {
        if !value() { fatalError(reason) }
    }
    static func main() {
        let epoch: UInt64 = 1_800_000_000
        let base = epoch * 1_000_000_000
        let sample = TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 51,
                                           systemBefore: base, systemAfter: base + 100)!
        check(sample.midpoint == base + 50 && sample.windowNS == 100, "Exact integer cross-timestamp")
        check(abs(sample.rawDifferenceSeconds - 1e-9) < 1e-18, "Positive nanosecond preserved at modern epoch")
        let negative = TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 49,
                                             systemBefore: base, systemAfter: base + 100)!
        check(abs(negative.rawDifferenceSeconds + 1e-9) < 1e-18, "Negative nanosecond preserved")
        check(TimeFlowCrossTimestamp(cardSeconds: nil, cardNanoseconds: 0, systemBefore: base, systemAfter: base) == nil, "Missing PHC withheld")
        check(TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 0, systemBefore: nil, systemAfter: nil) == nil, "Older helper cannot fabricate host time")
        check(TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 0, systemBefore: 0, systemAfter: 0) == nil, "Zero host time withheld")
        check(TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 1_000_000_000, systemBefore: base, systemAfter: base) == nil, "Invalid nanos withheld")
        check(TimeFlowCrossTimestamp(cardSeconds: .max, cardNanoseconds: 0, systemBefore: base, systemAfter: base) == nil, "Overflow withheld")
        check(TimeFlowCrossTimestamp(cardSeconds: .max / 1_000_000_000, cardNanoseconds: 999_999_999, systemBefore: base, systemAfter: base) == nil, "Addition overflow withheld")
        check(TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 0, systemBefore: base + 1, systemAfter: base) == nil, "Backward system step withheld")
        check(TimeFlowCrossTimestamp(cardSeconds: epoch, cardNanoseconds: 0, systemBefore: base, systemAfter: base + 1_000_000_001) == nil, "Excessive read window withheld")
        let unqualified = TimeFlowCrossTimestamp(cardSeconds: 10, cardNanoseconds: 0, systemBefore: base, systemAfter: base)!
        check(unqualified.rawDifferenceSeconds == Double(10) - Double(epoch), "No guessed UTC/TAI correction")
        var history = TimeFlowHistory()
        let now = Date()
        for index in 0..<200 { history.append(sample, identity: "card1", received: now.addingTimeInterval(Double(index))) }
        check(history.points.count == 180, "Bounded live history")
        history.append(sample, identity: "card1", received: now.addingTimeInterval(199))
        check(history.points.count == 180, "Duplicate receipts ignored")
        history.append(sample, identity: "card2", received: now)
        check(history.points.count == 1, "Identity change resets history")
        history.append(nil, identity: nil, received: nil)
        check(history.points.isEmpty, "Deselection resets history")
        for invalidNow in [99.0, 106.01, .nan, .infinity] {
            check(!TimeFlowFreshness.isFresh(connected: true, receivedUptime: 100, now: invalidNow), "Invalid/stale age withheld")
        }
        check(TimeFlowFreshness.isFresh(connected: true, receivedUptime: 100, now: 106), "Fresh bound")
        check(!TimeFlowFreshness.isFresh(connected: false, receivedUptime: 100, now: 101), "Disconnect revokes live state")
        print("PASS Time Flow precision, invalid timestamps, raw epoch, history identity/bounds and stale/disconnect tests")
    }
}
