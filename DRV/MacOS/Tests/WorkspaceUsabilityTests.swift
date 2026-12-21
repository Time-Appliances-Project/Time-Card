/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main enum WorkspaceUsabilityTests {
    static func main() throws {
        let suite = "TimeCardWorkspaceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(SA53RefreshPolicy.enabled(in: defaults))
        defaults.set(false, forKey: SA53RefreshPolicy.preferenceKey)
        precondition(!SA53RefreshPolicy.enabled(in: UserDefaults(suiteName: suite)!))
        defaults.set(true, forKey: SA53RefreshPolicy.preferenceKey)
        precondition(SA53RefreshPolicy.enabled(in: defaults))
        var policy = SA53RefreshPolicy()
        func mayRead(_ time: Double, enabled: Bool = true, supported: Bool = true,
                     busy: Bool = false, reviewing: Bool = false) -> Bool {
            policy.mayAttempt(enabled: enabled, supported: supported, busy: busy, reviewing: reviewing, at: time)
        }
        precondition(mayRead(0))
        precondition(!mayRead(0, enabled: false) && !mayRead(0, supported: false))
        precondition(!mayRead(0, busy: true) && !mayRead(0, reviewing: true))
        for time in [Double.nan, .infinity, -.infinity, -1] { precondition(!mayRead(time)) }
        policy.finished(success: true, at: 10)
        precondition(!mayRead(14.99) && mayRead(15))
        policy.finished(success: false, at: 15)
        precondition(!mayRead(44.99) && mayRead(45))
        precondition(!mayRead(60, busy: true) && !mayRead(60, reviewing: true))
        precondition(mayRead(60)) // Resume when reception/review ends.
        policy.reset()
        precondition(mayRead(0) && !mayRead(0, enabled: false)) // Card reconnect respects opt-out.

        let now = Date(timeIntervalSince1970: 1000)
        let clock = SA53Snapshot(capturedAt: now, serviceID: 1,
            values: ["device?": "MAC-SA53", "serial?": "fixture"], warnings: [])
        precondition(clock.isFresh(at: now) && clock.isFresh(at: now.addingTimeInterval(15)))
        precondition(!clock.isFresh(at: now.addingTimeInterval(15.001)))
        precondition(clock.canReviewControls(at: now.addingTimeInterval(120)))
        precondition(!clock.canReviewControls(at: now.addingTimeInterval(120.001)))
        precondition(!clock.isFresh(at: now.addingTimeInterval(-1)) && !clock.canReviewControls(at: now.addingTimeInterval(-1)))
        for values in [["device?": "MAC-SA53"], ["device?": "other", "serial?": "fixture"], ["device?": "MAC-SA53", "serial?": ""]] {
            precondition(!SA53Snapshot(capturedAt: now, serviceID: 1, values: values, warnings: []).canReviewControls(at: now))
        }
        let optional = "TotalRuntime: SA53 rejected the command, C3 error 100"
        let errors = ["Alarms: SA53 rejected the command, C3 error 100",
            "TotalRuntime: SA53 response timed out", "pn?: C3 response checksum missing or invalid.",
            "Phase: SA53 rejected the command, C3 error 1", "Refresh budget reached; remaining fields are unavailable.",
            optional + " additional failure"]
        let diagnostics = SA53TelemetryDiagnostics([optional] + errors)
        precondition(diagnostics.optionalRejections == [optional] && diagnostics.warnings == errors)
        func phase(_ values: [String: String]) -> SA53Snapshot {
            .init(capturedAt: now, serviceID: 1, values: values, warnings: [])
        }
        precondition(phase([:]).phaseQualification.contains("PPS input status is unavailable"))
        precondition(phase(["PpsInDetected": "0"]).phaseQualification.contains("No PPS input"))
        precondition(phase(["PpsInDetected": "1", "JamSyncing": "1"]).phaseQualification.contains("Jam sync is active"))
        let qualified = ["PpsInDetected": "1", "JamSyncing": "0", "Disciplining": "1", "Phase": "2.5"]
        precondition(phase(qualified).phaseMeasurement == 2.5 && phase(qualified).phaseQualification.contains("Diagnostic phase only"))
        var missingPhase = qualified; missingPhase["Phase"] = "nan"
        precondition(phase(missingPhase).phaseMeasurement == nil && phase(missingPhase).phaseQualification.contains("unavailable"))

        func route(_ direction: TimeCardSMADirection, _ function: UInt32, flags: UInt32 = 1) -> TimeCardSMARoute {
            .init(connector: 2, direction: direction, function: function, flags: flags, inputMap: 0, outputMap: 0)
        }
        var draft = TimeCardSMADraft()
        let fixedPPS = route(.input, 1, flags: 11)
        draft.load(fixedPPS)
        precondition(draft.direction == .input && draft.function == 1)
        precondition(draft.functions.first(where: { $0.id == draft.function })?.label == "PPS 1")
        draft.selectDirection(.input) // Same selection never resets readback.
        precondition(draft.function == 1 && !draft.canApply(to: fixedPPS))
        let fixedPHC = route(.output, 1, flags: 11)
        draft.load(fixedPHC)
        precondition(draft.functions.first(where: { $0.id == draft.function })?.label == "PHC")
        draft.function = 2
        precondition(!draft.canApply(to: fixedPHC))
        draft.selectDirection(.input)
        precondition(!draft.canApply(to: fixedPHC))
        let editable = route(.input, 1)
        draft.load(editable)
        draft.selectDirection(.output)
        precondition(draft.function == 0 && draft.canApply(to: editable))
        draft.selectDirection(.disabled)
        precondition(draft.functions.isEmpty && draft.canApply(to: editable))
        let unknown = route(.output, 0x10000)
        draft.load(unknown)
        precondition(draft.function == 0x10000 && draft.functions.last?.label == "Unknown function (0x10000)")
        precondition(!draft.canApply(to: unknown))
        draft.function = 1
        precondition(draft.canApply(to: unknown))
        precondition(!draft.canApply(to: route(.input, 0, flags: 0)))
        draft.load(nil)
        precondition(draft.direction == .disabled && draft.function == 0 && !draft.canApply(to: nil))

        func motion(_ age: Double) throws -> MotionSample {
            var bytes = [UInt8](repeating: 0, count: 144)
            func put(_ offset: Int, _ value: UInt32) {
                for i in 0..<4 { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
            }
            put(0, 144); put(4, 0x403 | 16); put(8, 6); put(16, 0x4a); put(36, 1); put(76, 256)
            return try MotionSample(bytes: bytes, timestamp: now.addingTimeInterval(-age))
        }
        let samples = try [motion(1), motion(0.5), motion(0)]
        precondition(MotionStatistics.readoutState(samples, running: true, now: now) == .live)
        precondition(MotionStatistics.readoutState(samples, running: false, now: now) == .historical)
        precondition(MotionStatistics.readoutState(samples, running: true, now: now.addingTimeInterval(3)) == .historical)
        precondition(MotionStatistics.readoutState(samples, running: true, now: now.addingTimeInterval(61)) == .unavailable)
        precondition(MotionStatistics.readoutState([], running: true, now: now) == .unavailable)
        let future = try motion(-1)
        precondition(MotionStatistics.readoutState([future], running: true, now: now) == .unavailable)
        precondition(MotionStatistics.observedRate(samples, now: now) == 2)
        precondition(MotionStatistics.observedRate([samples[0]], now: now) == nil)
        precondition(MotionStatistics.observedRate([samples[0], samples[0]], now: now) == nil)
        precondition(MotionStatistics.observedRate(Array(samples.reversed()), now: now) == nil)
        precondition(MotionStatistics.observedRate(samples, now: now.addingTimeInterval(61)) == nil)
        print("Workspace usability tests passed: SA53 defaults, persistence, cadence, retry, pause/resume, freshness, control gates; SMA fixed/unknown readback and edit isolation; motion live/history labels and observed cadence.")
    }
}
