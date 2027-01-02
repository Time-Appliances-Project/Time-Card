import Foundation

/// A virtual clock inside Time Card Studio. This never changes the iOS or macOS system clock.
@MainActor final class TimeStickClockSession {
    private let receiver: TimeStickMIDIReceiver
    private let hostPTM: TimeStickHostPTM
    private let pulses = TimeStickPulseScheduler()
    private var preview: TimeStickPulseScheduler?
    private var pulseError: String?
    private var fit = TimeStickClockFit()
    private var worker: Task<Void, Never>?
    private var revision: UInt64 = 0
    private var wall: (UInt64, TimeStickInstant)?
    private var lastScheduled: Int64?
    private var integral = 0.0, previousSample: UInt64 = 0
    private var direction = "fromStick", state = "idle", errorText: String?
    private var stopping = false
    private var ptm: TimeStickPTMCapture?
    private var ptmState = "not-checked"
    private var ptmError: String?
    private var hostPTMError: String?
    private var ptmDisabled = false
    private var nextPTM: UInt64 = 0
    private var hostCapture: TimeStickHostPTMSample?
    private var usingHostPTM = false
    private var phaseNs: Double?
    private(set) var active = false
    var controlsHardware: Bool { active && direction == "toStick" }
    init(receiver: TimeStickMIDIReceiver, hostPTM: TimeStickHostPTM = TimeStickHostPTM()) {
        self.receiver = receiver
        self.hostPTM = hostPTM
        pulses.failed = { [weak self] reason in self?.pulseError = reason }
        receiver.clockConnectionClosed = { [weak self] in self?.interrupt("Time Stick connection closed.") }
    }
    func start(direction: String) throws -> [String: Any] {
        guard !active, !stopping, preview == nil else { throw TimeStickClockError("Wait for the output check or stop the current clock bridge first.") }
        guard ["fromStick", "toStick"].contains(direction) else { throw TimeStickClockError("Invalid clock direction.") }
        self.direction = direction; active = true; state = "acquiring"; errorText = nil; pulseError = nil
        fit.reset(); wall = nil; integral = 0; previousSample = 0; lastScheduled = nil
        ptm=nil;ptmState="checking";ptmError=nil;ptmDisabled=false;nextPTM=0
        hostCapture=nil;usingHostPTM=false;phaseNs=nil;hostPTMError=nil
        revision &+= 1; let token = revision
        worker = Task { [weak self] in
            guard let self else { return }
            do {
                if direction == "toStick" {
                    self.wall = try TimeStickHostClock.wallAnchor()
                    try await self.receiver.clockStartHost()
                } else { try await self.receiver.clockProbe() }
                try self.check(token)
                var initial = true
                var attemptHostPTM = self.hostPTM.available
                let readyDeadline = try TimeStickHostClock.advance(TimeStickHostClock.now(), nanoseconds: 4e9)
                while true {
                    try self.check(token)
                    var observation: TimeStickClockObservation
                    do { observation = try await self.receiver.clockSample() }
                    catch {
                        if initial, direction == "toStick", TimeStickHostClock.now() < readyDeadline {
                            try await Task.sleep(nanoseconds: 100_000_000); continue
                        }
                        throw error
                    }
                    try self.check(token)
                    if attemptHostPTM {
                        do {
                            let identity = try self.receiver.clockUSBIdentity()
                            let captured = try await self.hostPTM.sample(serial:identity.serial,mac:identity.mac)
                            try self.check(token)
                            let after = try await self.receiver.clockSample()
                            try self.check(token)
                            guard after.run == observation.run, after.clockGeneration == observation.clockGeneration,
                                  captured.before >= observation.received, captured.after <= after.received else {
                                throw TimeStickClockError("The hardware clock changed during the PTM capture.")
                            }
                            if let old = self.hostCapture { try captured.check(after:old) }
                            observation = after; observation.hostPTM = captured
                            self.hostCapture = captured; self.usingHostPTM = true
                            self.ptmState = "host-correlated"; self.ptmError = nil
                        } catch {
                            try self.check(token)
                            if self.usingHostPTM { throw error }
                            // Select the fallback once, before any PTM mapping or
                            // pulse deadline exists. Never switch clocks mid-run.
                            attemptHostPTM = false; self.hostPTMError = error.localizedDescription
                            await self.hostPTM.close()
                        }
                    }
                    if initial, direction == "toStick" {
                        let target = try self.hostTime(observation.midpoint)
                        let current = try observation.mappedTime()
                        try await self.receiver.clockStep(from: current, to: target, generation: observation.run)
                        try self.check(token); initial = false
                        // A new epoch requires a completely new correlation.
                        self.fit.reset(); continue
                    }
                    initial = false
                    let oldRevision = self.fit.revision
                    try self.fit.add(observation)
                    if oldRevision != self.fit.revision, self.pulses.active {
                        self.stopOutputs("The Time Stick clock generation changed. Pulses stopped.")
                    }
                    if direction == "toStick" {
                        try self.validateWallClock()
                        guard observation.hostControlled else { throw TimeStickClockError("Time Stick left host clock mode.") }
                        var desired = 0.0
                        if self.fit.locked(at: TimeStickHostClock.now()) {
                            let target = try self.hostTime(observation.midpoint)
                            let phase = target.difference(try self.fit.time(at: observation.midpoint))
                            self.phaseNs = target.difference(try observation.mappedTime())
                            guard abs(phase) < 50e6 else { throw TimeStickClockError("Clock offset exceeded the correction range. Synchronize again.") }
                            let dt = self.previousSample == 0 ? 0 : min(0.5, max(0, TimeStickHostClock.interval(observation.midpoint, self.previousSample)/1e9))
                            self.integral = min(100_000, max(-100_000, self.integral + phase * 0.02 * dt))
                            desired = min(100_000, max(-100_000, self.integral + phase * 0.25))
                        }
                        let applied = (Double(observation.addend) - 2_147_483_648) / 2_147_483_648 * 1e9
                        let bounded = min(applied + 9_900, max(applied - 9_900, desired))
                        try await self.receiver.clockAdjust(ppb: Int32(bounded.rounded()), generation: observation.run)
                        self.previousSample = observation.midpoint
                        try self.check(token)
                    }
                    let now = TimeStickHostClock.now()
                    self.state = self.fit.locked(at: now) ? "locked" : "acquiring"
                    if self.pulses.active {
                        if self.fit.locked(at: now) {
                            do { try self.scheduleNext(now) } catch { self.stopOutputs(error.localizedDescription) }
                        } else { self.stopOutputs("Clock confidence was lost. Start pulses again after the bridge locks.") }
                    }
                    if !self.usingHostPTM, !self.ptmDisabled, now >= self.nextPTM {
                        do {
                            let sample=try await self.receiver.clockPTMSample()
                            try self.check(token)
                            if let old=self.ptm, sample.generation==old.generation, sample.sequence<=old.sequence {
                                throw TimeStickClockError("PTM capture sequence did not advance.")
                            }
                            self.ptm=sample;self.ptmState="available";self.ptmError=nil
                        } catch {
                            try self.check(token)
                            self.ptm=nil;self.ptmDisabled=true;self.ptmState="unavailable";self.ptmError=error.localizedDescription
                        }
                        self.nextPTM=try TimeStickHostClock.advance(TimeStickHostClock.now(),nanoseconds:1e9)
                    }
                    try await Task.sleep(nanoseconds: 200_000_000)
                }
            } catch {
                guard self.revision == token else { return }
                self.active = false; self.state = "failed"; self.errorText = error.localizedDescription
                self.pulses.stop(); self.worker = nil; self.stopping = true
                await self.hostPTM.close()
                if self.receiver.clockOwnsHost {
                    do { try await self.receiver.clockStopHost() }
                    catch { self.errorText = "\(self.errorText ?? "") Stop was not confirmed: \(error.localizedDescription)" }
                }
                self.stopping = false
            }
        }
        return snapshot()
    }
    private func check(_ token: UInt64) throws {
        guard revision == token, active, !Task.isCancelled else { throw CancellationError() }
    }
    private func hostTime(_ host: UInt64) throws -> TimeStickInstant {
        guard let wall else { throw TimeStickClockError("System clock reference is unavailable.") }
        // Rebase before the bounded instant helper would lose precision over long runs.
        return try wall.1.adding(TimeStickHostClock.interval(host, wall.0))
    }
    private func validateWallClock() throws {
        let current = try TimeStickHostClock.wallAnchor()
        guard abs(current.1.difference(try hostTime(current.0))) < 5e6 else {
            throw TimeStickClockError("System time changed. Stop and synchronize again before exporting it.")
        }
        // Follow gradual OS clock discipline. An abrupt step invalidates queued pulses.
        wall = current
    }
    func startPulses(_ options: [String: Any]) async throws -> [String: Any] {
        guard active, fit.locked(at: TimeStickHostClock.now()) else { throw TimeStickClockError("Wait for the clock bridge to lock before starting pulses.") }
        pulseError = nil
        let token = revision
        try await pulses.start(TimeStickPulseOptions(options))
        do {
            try check(token)
            guard fit.locked(at: TimeStickHostClock.now()) else { throw TimeStickClockError("Clock confidence was lost while preparing the outputs.") }
            lastScheduled = nil; try scheduleNext(TimeStickHostClock.now())
        } catch { pulses.stop(); throw error }
        return snapshot()
    }
    /// One local output check. It has no clock reference and cannot claim a synchronized second.
    @discardableResult func previewPulse(_ options: [String: Any]) async throws -> [String: Any] {
        guard !active, !stopping, preview == nil else { throw TimeStickClockError("Stop the bridge before testing a local pulse.") }
        let settings = try TimeStickPulseOptions(options), output = TimeStickPulseScheduler()
        preview = output
        var failure: String?
        output.failed = { failure = $0 }
        defer { if preview === output { cancelPreview() } }
        try await output.start(settings)
        guard preview === output else { throw CancellationError() }
        try output.schedule(at: TimeStickHostClock.advance(TimeStickHostClock.now(), nanoseconds: 550e6))
        // Includes the maximum calibration delay and torch duration. For audio,
        // wait for the playback callback rather than treating enqueue as success.
        try await Task.sleep(nanoseconds: 850_000_000)
        for _ in 0..<10 where ((settings.audio && output.audioPlayedBack == 0) || (settings.vibration && output.hapticFinished == 0)) && failure == nil && preview === output {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard preview === output else { throw CancellationError() }
        if let failure { throw TimeStickClockError(failure) }
        if settings.audio && output.audioPlayedBack == 0 { throw TimeStickClockError("The audio output did not report playback. Check media volume and use a speaker or wired output.") }
        if settings.vibration && output.hapticFinished == 0 { throw TimeStickClockError("The haptic engine did not report completion. Check vibration in Settings > Accessibility > Touch.") }
        let result = output.snapshot
        if settings.flashlight && result["torchOnCommands"] as? Int == 0 {
            let offset = result["torchCommandOffsetMs"] as? Double ?? 0
            throw TimeStickClockError(String(format: "The flashlight missed its deadline (%.1f ms). No flash was sent.", offset))
        }
        return result
    }
    private func cancelPreview() { preview?.stop(); preview = nil }
    private func stopOutputs(_ reason: String) { pulses.stop(); lastScheduled = nil; pulseError = reason }
    private func scheduleNext(_ now: UInt64) throws {
        let time = try fit.time(at: now)
        var second = time.seconds + 1
        var instant = try TimeStickInstant(seconds: second, nanoseconds: 0)
        var host = try fit.host(at: instant)
        if TimeStickHostClock.interval(host, now) < 400e6 {
            second += 1; instant = try TimeStickInstant(seconds: second, nanoseconds: 0); host = try fit.host(at: instant)
        }
        guard second != lastScheduled else { return }
        // Only one future second is queued. Later deadlines use the next fit.
        guard TimeStickHostClock.interval(host, now) <= 1.1e9 else { return }
        try pulses.schedule(at: host); lastScheduled = second
    }
    func stopPulses() -> [String: Any] { pulses.stop(); lastScheduled = nil; return snapshot() }
    func interrupt(_ reason: String) {
        cancelPreview()
        guard active else { return }
        // Cancel physical outputs synchronously before asynchronous USB cleanup.
        pulses.stop(); errorText = reason
        Task { await self.stop(reason: reason) }
    }
    func stop(reason: String? = nil) async -> [String: Any] {
        cancelPreview()
        guard !stopping else { return snapshot() }
        stopping = true; revision &+= 1; active = false; state = "stopping"
        ptm=nil;ptmState="stopped"
        ptmError=nil;hostPTMError=nil
        pulses.stop(); let old = worker; worker = nil; old?.cancel(); await old?.value
        await hostPTM.close()
        if receiver.clockOwnsHost {
            do { try await receiver.clockStopHost() }
            catch { errorText = "Stop was not confirmed: \(error.localizedDescription)" }
        }
        if let reason { errorText = reason }
        state = errorText == nil ? "idle" : "stopped"; stopping = false; return snapshot()
    }
    func requireHardwareAvailable() throws {
        guard !controlsHardware, !stopping else { throw TimeStickClockError("Stop the host-to-Time Stick clock bridge before changing timing controls.") }
    }
    func snapshot() -> [String: Any] {
        let now = TimeStickHostClock.now()
        var value: [String: Any] = ["active": active, "state": state, "direction": direction,
            "locked": active && fit.locked(at: now), "samples": fit.samples.count,
            "driftPPM": (fit.rate-1)*1e6, "pulses": pulses.snapshot,
            "sourceScale": direction == "toStick" ? "System UTC" : "Time Stick source seconds",
            "systemClockChanged": false, "physicalOnsetMeasured": false]
        value["clockTransport"] = usingHostPTM ? "usbPTM" : "usbMIDI"
        value["absoluteAccuracyQualified"] = false
        value["systemClockDisciplineAvailable"] = false
        if let phaseNs { value["hostOffsetNs"] = phaseNs }
        value["ptm"] = active ? (ptm?.snapshot(now:now) ?? ["state":ptmState,"valid":false,
            "hostCorrelated":false,"atomicCapture":false,"usedForClockFit":false]) : ["state":"inactive","valid":false,
            "hostCorrelated":false,"atomicCapture":false,"usedForClockFit":false]
        if active, usingHostPTM, let hostCapture { value["ptm"] = hostCapture.snapshot(now:now) }
        if let ptmError { value["ptmError"]=ptmError }
        if let hostPTMError { value["hostPTMError"]=hostPTMError }
        if let errorText { value["error"] = errorText }
        if let pulseError { value["pulseError"] = pulseError }
        if fit.uncertainty.isFinite {
            value["estimatedUncertaintyNs"] = fit.estimatedUncertainty(at: now)
            value["fitResidualNs"] = fit.residual
        }
        if let t = try? fit.time(at: now) { value["clock"] = t.dictionary }
        if let last = fit.samples.last {
            value["roundTripNs"] = last.roundTrip; value["midiTimestampUsed"] = last.midiTimestampUsed
            value["appliedPPB"] = (Double(last.addend)-2_147_483_648)/2_147_483_648*1e9
        }
        return value
    }
}
