/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

struct TimeCardLEDPlan: Equatable, Sendable {
    let led: TimeCardLEDKind
    let red: UInt32
    let green: UInt32
    let blue: UInt32
    let globalCurrent: UInt32
    let optional: Bool

    func matches(_ state: TimeCardLEDState) -> Bool {
        state.led == led && state.isPresent && state.isEnabled &&
            state.red == red && state.green == green && state.blue == blue &&
            state.globalCurrent == globalCurrent
    }
}

enum TimeCardLEDPolicy {
    static func gnssPlans(
        for snapshot: TimeCardDeviceSnapshot
    ) -> [TimeCardLEDPlan] {
        // The PHC may follow another clock source. Require a valid GNSS
        // indication before showing green, even when the PHC is synchronized.
        var gnss1 = TimeCardLEDPlan(
            led: .gnss1,
            red: 145,
            green: 64,
            blue: 0,
            globalCurrent: 96,
            optional: false
        )

        if snapshot.gnssTelemetryAvailable,
           let fixValid = snapshot.gnssFixValidityBitSet,
           let fixOK = snapshot.gnssFixOK,
           let satValid = snapshot.satelliteDataValid,
           let seenSatellites = snapshot.seenSatellites {
            if fixValid && fixOK {
                gnss1 = TimeCardLEDPlan(
                    led: .gnss1,
                    red: 0,
                    green: 180,
                    blue: 30,
                    globalCurrent: 96,
                    optional: false
                )
            } else if satValid && seenSatellites != 0 {
                gnss1 = TimeCardLEDPlan(
                    led: .gnss1,
                    red: 170,
                    green: 78,
                    blue: 0,
                    globalCurrent: 96,
                    optional: false
                )
            } else if fixValid {
                gnss1 = TimeCardLEDPlan(
                    led: .gnss1,
                    red: 180,
                    green: 0,
                    blue: 0,
                    globalCurrent: 96,
                    optional: false
                )
            }
        }

        return [
            gnss1,
            TimeCardLEDPlan(
                led: .gnss2,
                red: 145,
                green: 64,
                blue: 0,
                globalCurrent: 96,
                optional: true
            ),
        ]
    }

    static func smaPlan(
        for route: TimeCardSMARoute
    ) -> TimeCardLEDPlan? {
        guard route.isPresent, (1...4).contains(route.connector),
              let led = TimeCardLEDKind(rawValue: route.connector + 1) else {
            return nil
        }
        var red: UInt32 = 130
        var green: UInt32 = 55
        var blue: UInt32 = 0
        if route.isDisabled || route.direction == .disabled {
            red = 50
            green = 35
            blue = 0
        } else if route.direction == .input {
            red = 0
            green = 65
            blue = 180
        } else if route.direction == .output {
            red = 180
            green = 120
            blue = 0
        }
        return TimeCardLEDPlan(
            led: led,
            red: red,
            green: green,
            blue: blue,
            globalCurrent: 96,
            optional: false
        )
    }

    static func changes(_ plans: [TimeCardLEDPlan], from states: [TimeCardLEDState],
                        initialize: Bool) -> [TimeCardLEDPlan] {
        plans.filter { plan in
            let existing = states.first { $0.led == plan.led }
            if plan.optional, existing?.isPresent == false { return false }
            return initialize || existing.map { !plan.matches($0) } != false
        }
    }
}

// Pure scheduler, driven by a continuous monotonic clock and the app's I/O lease.
struct AutomaticLEDPolicyState {
    static let preferenceKey = "automaticLEDPolicyEnabled"
    private(set) var initialized = false
    private(set) var nextAttempt = 0.0

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? true
    }
    mutating func reset() { initialized = false; nextAttempt = 0 }
    func mayAttempt(enabled: Bool, ready: Bool, busy: Bool, at now: Double) -> Bool {
        enabled && ready && !busy && now.isFinite && now >= 0 && now >= nextAttempt
    }
    mutating func begin(at now: Double) { nextAttempt = now + 30 }
    mutating func succeeded(at now: Double) { initialized = true; nextAttempt = now + 5 }
}
