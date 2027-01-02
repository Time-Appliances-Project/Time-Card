import Foundation
import AVFoundation
import CoreHaptics

struct TimeStickPulseOptions {
    let audio: Bool, vibration: Bool, flashlight: Bool
    let duration: Double, audioAdvance: Double, vibrationAdvance: Double, flashlightAdvance: Double
    init(_ options: [String: Any]) throws {
        audio = options["audio"] as? Bool ?? true
        vibration = options["vibration"] as? Bool ?? false
        flashlight = options["flashlight"] as? Bool ?? false
        func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) throws -> Double {
            let n = (options[key] as? NSNumber)?.doubleValue ?? fallback
            guard n.isFinite, range.contains(n) else { throw TimeStickClockError("Invalid pulse setting: \(key).") }
            return n / 1000
        }
        duration = try number("durationMs", 80, 5...100)
        audioAdvance = try number("audioAdvanceMs", 0, -100...100)
        vibrationAdvance = try number("vibrationAdvanceMs", 0, -100...100)
        flashlightAdvance = try number("flashlightAdvanceMs", 0, -100...100)
        guard audio || vibration || flashlight else { throw TimeStickClockError("Select at least one pulse output.") }
    }
}

/// Torch commands have no hardware scheduling API. A serial queue bounds the on-time
/// independently of the UI thread, and a generation cancels every queued pulse.
private final class TimeStickTorch {
    private let queue = DispatchQueue(label: "org.ispcs.clock.torch", qos: .userInteractive)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var onCommands = 0, missed = 0
    private var dispatchOffsetMs = 0.0
    var counts: (on: Int, missed: Int, dispatchMs: Double) { lock.withLock { (onCommands, missed, dispatchOffsetMs) } }
    // All timer ownership is confined to queue. DispatchQueue.asyncAfter may
    // coalesce short one-shot deadlines, including the off edge.
    private var timers: [UUID: DispatchSourceTimer] = [:]
    private let device: AVCaptureDevice
    var failed: (String) -> Void = { _ in }
    init(_ device: AVCaptureDevice) { self.device = device }
    private func arm(_ deadline: DispatchTime, action: @escaping () -> Void) {
        let id = UUID(), timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timers[id] = timer
        timer.setEventHandler { [weak self] in self?.timers.removeValue(forKey: id)?.cancel(); action() }
        timer.schedule(deadline: deadline, leeway: .nanoseconds(0)); timer.activate()
    }
    func schedule(host: UInt64, duration: Double) {
        let token = lock.withLock { generation }
        let delay = max(0, TimeStickHostClock.interval(host, TimeStickHostClock.now()) / 1e9)
        let deadline = DispatchTime.now() + delay
        queue.async { [weak self] in
            guard let self, self.lock.withLock({ self.generation == token }) else { return }
            self.arm(deadline) { [weak self] in self?.turnOn(host: host, duration: duration, token: token) }
        }
    }
    private func turnOn(host: UInt64, duration: Double, token: UInt64) {
        guard lock.withLock({ generation == token }) else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            guard device.isTorchAvailable else { throw TimeStickClockError("Flashlight is unavailable.") }
            let offset = TimeStickHostClock.interval(TimeStickHostClock.now(), host)
            lock.withLock { dispatchOffsetMs = offset / 1e6 }
            // A best-effort flash can start slightly late, but never replay a
            // missed pulse after suspension or beyond its intended duration.
            guard abs(offset) <= min(duration * 1e9, 20e6) else { lock.withLock { missed += 1 }; return }
            guard lock.withLock({ generation == token }) else { return }
            try device.setTorchModeOn(level: 0.15)
            lock.withLock { onCommands += 1 }
        } catch { failed(error.localizedDescription); return }
        arm(.now() + duration) { [weak self] in self?.off() }
    }
    private func off() {
        do { try device.lockForConfiguration(); device.torchMode = .off; device.unlockForConfiguration() }
        catch { failed("Could not turn off the flashlight: \(error.localizedDescription)") }
    }
    func stop() {
        lock.withLock { generation &+= 1 }
        queue.async { [self] in
            timers.values.forEach { $0.cancel() }; timers.removeAll(); off()
        }
    }
}

@MainActor final class TimeStickPulseScheduler {
    private var engine: AVAudioEngine?, player: AVAudioPlayerNode?, buffer: AVAudioPCMBuffer?
    private var haptics: CHHapticEngine?, hapticPlayers: [CHHapticPatternPlayer] = []
    private var torch: TimeStickTorch?, options: TimeStickPulseOptions?
    private var observers: [NSObjectProtocol] = []
    private(set) var active = false
    private(set) var scheduled = 0
    private(set) var audioPlayedBack = 0
    private var hapticStarts = 0
    private(set) var hapticFinished = 0
    private(set) var sampleRate = 0.0, audioLatency = 0.0
    private var revision: UInt64 = 0
    private var audioSessionActive = false
    private var startupError: String?
    var failed: (String) -> Void = { _ in }
    static var capabilities: [String: Any] {
        ["audio": true, "vibration": CHHapticEngine.capabilitiesForHardware().supportsHaptics,
         "flashlight": AVCaptureDevice.default(for: .video)?.hasTorch == true]
    }
    func start(_ settings: TimeStickPulseOptions) async throws {
        stop(); let token = revision
        scheduled = 0; audioPlayedBack = 0; hapticStarts = 0; hapticFinished = 0; sampleRate = 0; audioLatency = 0; startupError = nil
        do {
            if settings.flashlight {
                guard let camera = AVCaptureDevice.default(for: .video), camera.hasTorch else { throw TimeStickClockError("This device has no flashlight.") }
                var authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                if !authorized { authorized = await AVCaptureDevice.requestAccess(for: .video) }
                guard revision == token, !Task.isCancelled else { throw CancellationError() }
                guard authorized else { throw TimeStickClockError("Allow camera access in Settings to use the flashlight demo.") }
                let light = TimeStickTorch(camera)
                light.failed = { [weak self] text in Task { @MainActor in self?.fail(text, token: token) } }
                torch = light
            }
            if settings.audio {
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [])
                try session.setPreferredIOBufferDuration(0.005)
                try session.setActive(true); audioSessionActive = true
                let wireless: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay]
                guard !session.currentRoute.outputs.contains(where: { wireless.contains($0.portType) }) else {
                    throw TimeStickClockError("Use the speaker or a wired audio output for precision pulses.")
                }
                #endif
                let e = AVAudioEngine(), p = AVAudioPlayerNode()
                e.attach(p)
                let rate = e.outputNode.outputFormat(forBus: 0).sampleRate
                guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                      let pulse = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * settings.duration)) else {
                    throw TimeStickClockError("Audio output is unavailable.")
                }
                pulse.frameLength = pulse.frameCapacity
                let frames = Int(pulse.frameLength), ramp = max(1, Int(rate * 0.001))
                for i in 0..<frames {
                    let envelope = min(1, Double(min(i, frames - 1 - i)) / Double(ramp))
                    pulse.floatChannelData![0][i] = Float(0.2 * envelope * sin(2 * .pi * 1000 * Double(i) / rate))
                }
                e.connect(p, to: e.mainMixerNode, format: format)
                engine = e; player = p; buffer = pulse
                e.prepare(); try e.start(); p.play()
                sampleRate = rate; audioLatency = p.outputPresentationLatency
                guard audioLatency.isFinite, audioLatency >= 0, audioLatency < 0.25 else { throw TimeStickClockError("Audio output latency is unsuitable for this demo.") }
                #if os(iOS)
                let route = session.currentRoute.outputs.map(\.uid)
                observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        if session.currentRoute.outputs.map(\.uid) != route {
                            self?.fail("Audio output changed. Check the route and start pulses again.", token: token)
                        }
                    }
                })
                for (name, source) in [(AVAudioSession.interruptionNotification, session as AnyObject),
                                        (AVAudioSession.mediaServicesWereResetNotification, session),
                                        (.AVAudioEngineConfigurationChange, e)] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: source, queue: .main) { [weak self] _ in
                        Task { @MainActor in self?.fail("Audio playback was interrupted. Start pulses again.", token: token) }
                    })
                }
                #else
                observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object:e, queue:.main) { [weak self] _ in
                    Task { @MainActor in self?.fail("Audio route changed. Start pulses again.", token: token) }
                })
                #endif
            }
            if settings.vibration {
                guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { throw TimeStickClockError("Scheduled vibration is unavailable on this device.") }
                let e = try CHHapticEngine(); haptics = e
                e.playsHapticsOnly = true; e.isAutoShutdownEnabled = false
                e.resetHandler = { [weak self] in Task { @MainActor in self?.fail("Haptic engine reset. Pulses stopped.", token: token) } }
                e.stoppedHandler = { [weak self] _ in Task { @MainActor in self?.fail("Haptic engine stopped. Pulses stopped.", token: token) } }
                try await e.start()
            }
            guard revision == token, !Task.isCancelled else { throw CancellationError() }
            if let startupError { throw TimeStickClockError(startupError) }
            options = settings; active = true
        } catch { if revision == token { stop() }; throw error }
    }
    func schedule(at host: UInt64) throws {
        guard active, let options else { return }
        let lead = TimeStickHostClock.interval(host, TimeStickHostClock.now()) / 1e9
        guard lead >= 0.3, lead <= 1.5 else { throw TimeStickClockError("Pulse scheduling deadline was missed.") }
        if let player, let buffer {
            let render = try TimeStickHostClock.advance(host, nanoseconds: -(audioLatency + options.audioAdvance) * 1e9)
            guard TimeStickHostClock.interval(render, TimeStickHostClock.now()) > 30e6 else { throw TimeStickClockError("Audio scheduling deadline was missed.") }
            let token = revision
            player.scheduleBuffer(buffer, at: AVAudioTime(hostTime: render), options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.active, self.revision == token else { return }
                    self.audioPlayedBack += 1
                }
            }
        }
        if let haptics {
            let before = TimeStickHostClock.now(), engineTime = haptics.currentTime, after = TimeStickHostClock.now()
            guard TimeStickHostClock.interval(after, before) < 1e6 else { throw TimeStickClockError("Haptic clock observation was delayed.") }
            let at = engineTime + TimeStickHostClock.interval(host, before + (after - before)/2)/1e9 - options.vibrationAdvance
            let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.7),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 1)
            ], relativeTime: 0, duration: options.duration)
            let p = try haptics.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
            let token = revision
            p.completionHandler = { [weak self] error in
                Task { @MainActor in
                    guard let self, self.active, self.revision == token else { return }
                    if let error { self.fail("Vibration playback failed: " + error.localizedDescription, token: token) }
                    else { self.hapticFinished += 1 }
                }
            }
            try p.start(atTime: at); hapticPlayers.append(p); hapticStarts += 1
            if hapticPlayers.count > 3 { hapticPlayers.removeFirst() }
        }
        if let torch { torch.schedule(host: try TimeStickHostClock.advance(host, nanoseconds: -options.flashlightAdvance*1e9), duration: options.duration) }
        scheduled += 1
    }
    private func fail(_ reason: String, token: UInt64) {
        guard revision == token else { return }
        guard active else { startupError = reason; return }
        stop(); failed(reason)
    }
    func stop() {
        revision &+= 1; active = false; options = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers.removeAll()
        player?.stop(); engine?.stop(); player = nil; engine = nil; buffer = nil
        for p in hapticPlayers { try? p.stop(atTime: CHHapticTimeImmediate) }; hapticPlayers.removeAll()
        haptics?.stoppedHandler = { _ in }; haptics?.resetHandler = {}; haptics?.stop(); haptics = nil
        torch?.stop(); torch = nil
        #if os(iOS)
        if audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        }
        #endif
    }
    var snapshot: [String: Any] {
        let light = torch?.counts
        return ["active": active, "scheduled": scheduled, "audioPlayedBack": audioPlayedBack, "sampleRate": sampleRate,
         "hapticStarts": hapticStarts, "hapticFinished": hapticFinished, "torchOnCommands": light?.on ?? 0, "torchMisses": light?.missed ?? 0,
         "torchCommandOffsetMs": light?.dispatchMs ?? 0,
         "audioPresentationLatencyMs": audioLatency * 1000, "capabilities": Self.capabilities,
         "flashlightTiming": "bestEffort", "physicalOnsetMeasured": false]
    }
}
