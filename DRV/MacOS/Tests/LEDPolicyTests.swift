/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main
enum LEDPolicyTests {
    static func snapshot(valid: UInt64 = 0x1ff, sync: UInt32 = 1,
                         fix: UInt32 = (1 << 28) | (1 << 16), satellites: UInt32 = 0x1000f) -> TimeCardDeviceSnapshot {
        TimeCardDeviceSnapshot(service: .init(id: 1), abiVersion: 12, driverVersion: 28,
            vendorID: 0x1d9b, deviceID: 0x0400, pciRevision: 0, boardProfile: 1, layout: 1,
            advertisedMSIXVectors: 0, barSize: 0x2000000, clockOffset: 0x1000000,
            todOffset: 0x1050000, capabilities: 0x10f, validFields: valid,
            clockVersion: 0, clockStatus: sync, clockSelect: 0, todVersion: 0,
            todStatus: 0, utcStatus: 0, leap: 0, gnssStatus: fix, satellites: satellites,
            cardSeconds: 0, cardNanoseconds: 0, systemTimeBeforeNanoseconds: 0,
            systemTimeAfterNanoseconds: 0)
    }
    static func state(_ plan: TimeCardLEDPlan, flags: UInt32 = 3,
                      red: UInt32? = nil, current: UInt32? = nil) -> TimeCardLEDState {
        .init(led: plan.led, flags: flags, red: red ?? plan.red, green: plan.green,
              blue: plan.blue, globalCurrent: current ?? plan.globalCurrent,
              muxChannelMask: 0, controllerStatus: 0, interruptStatus: 0,
              openOutputMask: 0, shortOutputMask: 0)
    }
    static func main() {
        let suite = "TimeCardLEDPolicyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(AutomaticLEDPolicyState.enabled(in: defaults))
        defaults.set(false, forKey: AutomaticLEDPolicyState.preferenceKey)
        precondition(!AutomaticLEDPolicyState.enabled(in: UserDefaults(suiteName: suite)!))
        defaults.set(true, forKey: AutomaticLEDPolicyState.preferenceKey)
        precondition(AutomaticLEDPolicyState.enabled(in: defaults))

        var scheduler = AutomaticLEDPolicyState()
        precondition(!scheduler.initialized)
        precondition(scheduler.mayAttempt(enabled: true, ready: true, busy: false, at: 0))
        for now in [Double.nan, Double.infinity, -1] {
            precondition(!scheduler.mayAttempt(enabled: true, ready: true, busy: false, at: now))
        }
        precondition(!scheduler.mayAttempt(enabled: false, ready: true, busy: false, at: 0))
        precondition(!scheduler.mayAttempt(enabled: true, ready: false, busy: false, at: 0))
        precondition(!scheduler.mayAttempt(enabled: true, ready: true, busy: true, at: 0))
        scheduler.begin(at: 10)
        precondition(!scheduler.mayAttempt(enabled: true, ready: true, busy: false, at: 39))
        precondition(scheduler.mayAttempt(enabled: true, ready: true, busy: false, at: 40))
        scheduler.succeeded(at: 40)
        precondition(scheduler.initialized)
        precondition(!scheduler.mayAttempt(enabled: true, ready: true, busy: false, at: 44))
        precondition(scheduler.mayAttempt(enabled: true, ready: true, busy: false, at: 45))
        scheduler.reset()
        precondition(!scheduler.initialized && scheduler.nextAttempt == 0)

        let plans = TimeCardLEDPolicy.gnssPlans(for: snapshot())
        precondition(plans.count == 2 && plans[0].green == 180 && plans[1].optional)
        let known = plans.map { state($0) }
        precondition(TimeCardLEDPolicy.changes(plans, from: known, initialize: false).isEmpty)
        precondition(TimeCardLEDPolicy.changes(plans, from: known, initialize: true) == plans)
        precondition(TimeCardLEDPolicy.changes(plans, from: [known[0], state(plans[1], flags: 0)], initialize: true) == [plans[0]])
        precondition(TimeCardLEDPolicy.changes(plans, from: [], initialize: false) == plans)
        for changed in [state(plans[0], flags: 1), state(plans[0], red: 255), state(plans[0], current: 20)] {
            precondition(!plans[0].matches(changed))
            precondition(TimeCardLEDPolicy.changes([plans[0]], from: [changed], initialize: false) == [plans[0]])
        }
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(valid: 2))[0].red == 145)
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(valid: 2, sync: 0))[0].red == 145)
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(fix: 0))[0].red == 170)
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(fix: 0, satellites: 0))[0].red == 145)
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(fix: 1 << 16, satellites: 0))[0].red == 145)
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(fix: 1 << 28, satellites: 0))[0].red == 180)
        precondition(TimeCardLEDPolicy.gnssPlans(for: snapshot(sync: 0))[0].green == 180)
        for connector in UInt32(1)...4 {
            for direction in [TimeCardSMADirection.input, .output, .disabled] {
                let route = TimeCardSMARoute(connector: connector, direction: direction,
                    function: 0, flags: 1, inputMap: 0, outputMap: 0)
                let plan = TimeCardLEDPolicy.smaPlan(for: route)!
                precondition(plan.led.rawValue == connector + 1 && plan.globalCurrent == 96)
                switch direction {
                case .input: precondition(plan.red == 0 && plan.green == 65 && plan.blue == 180)
                case .output: precondition(plan.red == 180 && plan.green == 120 && plan.blue == 0)
                case .disabled: precondition(plan.red == 50 && plan.green == 35 && plan.blue == 0)
                }
                precondition(TimeCardLEDPolicy.changes([plan], from: [state(plan)], initialize: false).isEmpty)
                if direction == .output {
                    // Existing installations must replace the former green output on the next policy pass.
                    let oldGreen = TimeCardLEDPlan(led: plan.led, red: 0, green: 165, blue: 30,
                        globalCurrent: 96, optional: false)
                    precondition(TimeCardLEDPolicy.changes([plan], from: [state(oldGreen)], initialize: false) == [plan])
                }
            }
        }
        for connector in [UInt32(0), 5, UInt32.max] {
            precondition(TimeCardLEDPolicy.smaPlan(for: .init(connector: connector,
                direction: .input, function: 0, flags: 1, inputMap: 0, outputMap: 0)) == nil)
        }
        precondition(TimeCardLEDPolicy.smaPlan(for: .init(connector: 1,
            direction: .input, function: 0, flags: 0, inputMap: 0, outputMap: 0)) == nil)
        print("Automatic LED policy tests passed: defaults, persistence, deferral, retry, reconnect, idempotence, readback, optional LEDs, GNSS and SMA colors.")
    }
}
