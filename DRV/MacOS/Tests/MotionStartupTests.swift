/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import simd

@main enum MotionStartupTests {
    static func testMounting() {
        let frame = MotionFrame(windows: true, profile: 4, chip: "BNO08x")
        precondition(frame == .wiwi && MotionFrame(windows: false, profile: 6, chip: "BNO08x") == frame)
        precondition(MotionFrame(windows: true, profile: 6, chip: "BNO08x") == .sensor)
        precondition(MotionFrame(windows: false, profile: 4, chip: "BNO08x") == .sensor)
        precondition(MotionFrame(windows: true, profile: 4, chip: "BNO055") == .sensor)
        precondition(frame.attitude(nil) == nil)
        precondition(frame.attitude(MotionQuaternion(x: 0, y: 0, z: 0, w: 0)) == nil)
        let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0), z = SIMD3<Double>(0, 0, 1)
        let upright = simd_quatd(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
        func pose(_ q: simd_quatd) -> simd_quatd {
            frame.attitude(MotionQuaternion(x: q.imag.x, y: q.imag.y, z: q.imag.z, w: q.real))!
        }
        func centered(_ board: simd_quatd) -> simd_quatd {
            let angles = frame.camera(for: board)
            return simd_quatd(angle: angles.y, axis: x) * simd_quatd(angle: angles.x, axis: y) * board
        }
        let start = centered(pose(upright))
        precondition(start.act(-x).z > 0.85 && start.act(y).y > 0.90)
        for heading in [-179.0, -90, 0, 45, 179] {
            let board = pose(simd_quatd(angle: heading * .pi / 180, axis: z) * upright)
            precondition(simd_distance(centered(board).act(x), start.act(x)) < 1e-8)
            precondition(simd_distance(board.act(y), y) < 1e-8)
        }
        let pitch = simd_quatd(angle: .pi / 6, axis: x)
        precondition(simd_distance(centered(pose(pitch * upright)).act(y), (start * pitch).act(y)) < 1e-8)
        let live = pose(simd_quatd(ix: -0.41119, iy: 0.56586, iz: 0.38043, r: 0.60498))
        precondition(simd_distance(live.inverse.act(y), simd_normalize(SIMD3(-0.61, 9.05, 0.20))) < 0.005)
        print("WiWi pose tests passed for both profile schemes, invalid data, headings, tilt and gravity.")
    }

    static func main() {
        testMounting()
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
