/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main enum MotionStartupTests {
    static func main() {
        let suite = "TimeCardMotionStartupTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(AutomaticMotionPolicy.enabled(in: defaults))
        defaults.set(false, forKey: AutomaticMotionPolicy.preferenceKey)
        precondition(!AutomaticMotionPolicy.enabled(in: UserDefaults(suiteName: suite)!))
        defaults.set(true, forKey: AutomaticMotionPolicy.preferenceKey)
        precondition(AutomaticMotionPolicy.enabled(in: defaults))

        var policy = AutomaticMotionPolicy()
        func next(_ now: Double, enabled: Bool = true, supported: Bool = true, busy: Bool = false) -> UInt32? {
            policy.nextMode(enabled: enabled, supported: supported, busy: busy, now: now)
        }
        precondition(next(0) == 1 && next(0, enabled: false) == nil)
        precondition(next(0, supported: false) == nil && next(0, busy: true) == nil)
        for time in [Double.nan, .infinity, -1] { precondition(next(time) == nil) }
        policy.began(mode: 1)
        precondition(policy.reportsRequested)
        policy.succeeded(mode: 1, hasReports: true, now: 0)
        precondition(policy.configured && next(0.1) == nil && next(0.25) == 0)
        policy.succeeded(mode: 0, hasReports: true, now: 1)
        precondition(next(1.1) == nil && next(1.25) == 0)
        precondition(next(100, busy: true) == nil) // A receiver owns the card.
        precondition(next(100) == 1) // Resume/resubscribe after a long pause.
        policy.began(mode: 1)
        policy.succeeded(mode: 1, hasReports: false, now: 100)
        precondition(next(103) == 0 && next(106) == 1) // Empty-report recovery is bounded.
        policy.began(mode: 1)
        policy.failed(now: 106)
        precondition(!policy.configured && next(135) == nil && next(136) == 1)
        precondition(next(136, enabled: false, busy: true) == nil) // No stop during GNSS.
        precondition(next(136, enabled: false) == 2) // Clean up even after a partial start.
        policy.succeeded(mode: 2, hasReports: false, now: 136)
        precondition(!policy.configured && !policy.reportsRequested)
        precondition(next(140, enabled: false) == nil && next(140) == 1)
        policy.began(mode: 1)
        policy.succeeded(mode: 1, hasReports: true, now: 140)
        policy.retryNow()
        precondition(next(140, enabled: false) == 2) // Saved off takes effect immediately when idle.
        policy.ownershipInterrupted()
        precondition(!policy.configured && policy.reportsRequested && next(140) == 1)
        precondition(next(140, enabled: false) == 2) // Opt-out during remote ownership still cleans up our reports.
        policy.reset()
        policy.ownershipInterrupted()
        precondition(!policy.configured && !policy.reportsRequested && next(0) == 1)
        precondition(next(0, enabled: false) == nil) // Reconnect never overrides opt-out.
        print("Automatic IMU tests passed: default on, saved opt-out, startup, busy/unsupported gates, polling cadence, GNSS pause/resume, stale recovery, failure backoff, deferred stop, reconnect.")
    }
}
