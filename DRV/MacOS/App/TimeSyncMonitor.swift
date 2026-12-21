/* SPDX-License-Identifier: BSD-3-Clause */
import Darwin
import Foundation

enum TimeSyncMonotonic {
    static func now() -> Double {
        var scale = mach_timebase_info_data_t(); mach_timebase_info(&scale)
        return Double(mach_continuous_time()) * Double(scale.numer) / Double(scale.denom) / 1_000_000_000
    }
}

typealias TimeSyncEvent = ReceiverSessionEvent
private struct ReceiverDelivery: Sendable {
    let state: ReceiverAcquisitionState
    let transmitted: Int
}

@MainActor final class TimeSyncMonitor: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var stopping = false
    @Published private(set) var message = "Start a live GNSS session to qualify receiver time. No clocks will be changed."
    @Published private(set) var assessment = ReceiverTimeEvidence().assessment(at: 0)
    @Published private(set) var events: [TimeSyncEvent] = []
    @Published private(set) var receivedBytes = 0
    @Published private(set) var transmittedBytes = 0
    @Published private(set) var badFrames = 0
    @Published private(set) var discardedBytes = 0
    @Published private(set) var uartErrors = 0
    @Published private(set) var liveReceiver = LiveReceiverState()
    @Published private(set) var sessionPort: TimeCardUARTPort = .gnss
    @Published private(set) var sessionBaud: UInt32 = 115_200
    @Published private(set) var operatingSystemTimeService = "Unknown; clock ownership has not been granted."
    private var evidence = ReceiverTimeEvidence()
    private var acquisition = ReceiverAcquisitionState()
    private var descriptor: TimeCardServiceDescriptor?
    private weak var monitor: TimeCardMonitor?
    private var worker: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var serviceCheckInProgress = false
    deinit { worker?.cancel() }

    func bind(_ monitor: TimeCardMonitor) {
        self.monitor = monitor
        let selected = monitor.state == .connected ? monitor.services.first { $0.id == monitor.selectedServiceID } : nil
        if selected?.id != descriptor?.id {
            stop(); generation &+= 1; evidence = ReceiverTimeEvidence(); liveReceiver = LiveReceiverState()
            assessment = evidence.assessment(at: TimeSyncMonotonic.now()); events = []
            receivedBytes = 0; transmittedBytes = 0; badFrames = 0; discardedBytes = 0
        }
        descriptor = selected
    }

    func start(port: TimeCardUARTPort, baud: UInt32, poll: Bool) {
        guard !running, !stopping, let descriptor, let monitor,
              [.gnss, .gnss2].contains(port), monitor.snapshot?.supportsUARTWrite == true,
              monitor.beginTimeReferenceSession() else {
            message = "Connect a supported card and finish other hardware operations first."; return
        }
        generation &+= 1; let token = generation
        evidence = ReceiverTimeEvidence(); assessment = evidence.assessment(at: TimeSyncMonotonic.now())
        events = []; receivedBytes = 0; transmittedBytes = 0; badFrames = 0; discardedBytes = 0; uartErrors = 0
        liveReceiver = LiveReceiverState(); acquisition = ReceiverAcquisitionState(); sessionPort = port; sessionBaud = baud
        running = true; message = "Opening \(port.label) at \(baud) baud. Close other card-control programs."
        worker = Task { [weak self] in
            let (updates, continuation) = AsyncStream<ReceiverDelivery>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let job = Task.detached(priority: .userInitiated) { () -> String? in
                defer { continuation.finish() }
                do {
                    try await monitor.waitForReceiverIO()
                    try TimeCardClient.withUARTStream(for: descriptor, port: port, baudRate: baud) { stream in
                        let started = TimeSyncMonotonic.now()
                        // Clear stale FIFO/error state before collecting a new session.
                        while !Task.isCancelled && TimeSyncMonotonic.now() - started < 0.2 { _ = try stream.read() }
                        var state = ReceiverAcquisitionState(), tx = 0
                        var nextPublish = started, nextPoll = started + 0.3, queryIndex = 0
                        let queries = TimeCardUBXPoll.allCases.filter { ["MON-VER", "NAV-TIMEUTC", "NAV-TIMEGPS", "NAV-TIMELS", "NAV-PVT", "NAV-SAT", "TIM-SVIN", "MON-RF", "TIM-TP"].contains($0.label) }
                        var lastRead = TimeSyncMonotonic.now()
                        while !Task.isCancelled && TimeSyncMonotonic.now() - started < 86_400 {
                            let read = try stream.read()
                            let now = TimeSyncMonotonic.now()
                            // Sleep/wake or scheduling stalls cannot preserve live time evidence.
                            if now - lastRead > 1 { state.ingest([], lineStatus: 2, at: now) }
                            lastRead = now
                            state.ingest(read.data, lineStatus: read.lineStatus, at: now)
                            if poll && read.data.isEmpty && now >= nextPoll {
                                let query = queries[queryIndex % queries.count]
                                let key = UInt16(query.messageClass) << 8 | UInt16(query.messageID)
                                // Active receiver messages need no redundant polling. Space all requests.
                                if state.live.frame(key, at: now) == nil &&
                                    !(query.messageClass == 1 && [0x20, 0x21, 0x26].contains(query.messageID) && state.assessment(at: now).qualified) {
                                    tx += try stream.poll(query.packet)
                                }
                                if queryIndex % queries.count == 0,
                                   state.live.frame(0x068b, at: now) == nil,
                                   let identity = state.live.frame(0x0a04, at: now).flatMap(ReceiverIdentity.init), identity.supportsF9Configuration {
                                    tx += try stream.poll(ReceiverWire.surveyQuery)
                                }
                                queryIndex += 1; nextPoll = now + 0.5
                            }
                            if now >= nextPublish {
                                continuation.yield(ReceiverDelivery(state: state, transmitted: tx))
                                nextPublish = now + 0.25
                            }
                        }
                    }
                    return nil
                } catch { return error.localizedDescription }
            }
            let failure = await withTaskCancellationHandler(operation: {
                for await update in updates { self?.accept(update, token: token) }
                return await job.value
            }, onCancel: { job.cancel() })
            monitor.endTimeReferenceSession()
            monitor.updateReceiverCounts(nil, port: port, received: 0)
            guard let self else { return }
            self.running = false; self.stopping = false; self.worker = nil
            self.evidence = ReceiverTimeEvidence(); self.liveReceiver = LiveReceiverState()
            self.assessment = self.evidence.assessment(at: TimeSyncMonotonic.now())
            self.message = failure.map { "Session stopped: " + $0 } ?? "Session stopped; time evidence invalidated. No PHC, oscillator, receiver-persistent, or macOS clock settings changed."
        }
    }

    func stop() {
        guard running else { return }
        stopping = true
        // Revoke evidence immediately, before waiting for a bounded UART call.
        evidence = ReceiverTimeEvidence(); liveReceiver = LiveReceiverState()
        monitor?.updateReceiverCounts(nil, port: sessionPort, received: 0)
        assessment = evidence.assessment(at: TimeSyncMonotonic.now())
        worker?.cancel()
    }

    func currentAssessment(at now: Double) -> ReceiverTimeAssessment {
        running && !stopping ? acquisition.assessment(at: now) : ReceiverTimeEvidence().assessment(at: now)
    }

    private func accept(_ update: ReceiverDelivery, token: UInt64) {
        guard token == generation, running, !stopping else { return }
        let state = update.state, now = TimeSyncMonotonic.now()
        acquisition = state; evidence = state.evidence; liveReceiver = state.live
        events = state.events; receivedBytes = state.receivedBytes; transmittedBytes = update.transmitted
        badFrames = state.badFrames; uartErrors = state.uartErrors; discardedBytes = state.discardedBytes
        assessment = state.assessment(at: now)
        let satelliteFrame = state.live.frame(0x0135, at: now)
        let validSatellites = satelliteFrame.flatMap { frame -> [ReceiverSatelliteSignal]? in
            let p = frame.payload
            return p.count >= 8 && p[4] == 1 && p.count == 8 + Int(p[5]) * 12 ? frame.navSatelliteSignals : nil
        }
        monitor?.updateReceiverCounts(validSatellites, port: sessionPort,
            received: state.live.entries[0x0135]?.received ?? 0)
        message = receivedBytes == 0 ? "No receiver bytes yet. Check the selected UART, baud rate, receiver power, and card routing."
            : assessment.qualified ? "Receiver UTC/GPS/leap data agree. UART arrival is not a precision time transfer or PHC epoch association."
            : "Receiving data; reference qualification is blocked. See the reasons below."
    }

    func refreshTimeServiceStatus() {
        #if APP_STORE
        operatingSystemTimeService = "System time-service ownership is unavailable in the sandboxed build. Check Date & Time settings separately. No clock control is enabled."
        return
        #else
        guard !serviceCheckInProgress else { return }
        serviceCheckInProgress = true
        Task {
            let status = await Task.detached(priority: .utility) {
                let task = Process(); let pipe = Pipe()
                task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                task.arguments = ["print", "system/com.apple.timed"]
                task.standardOutput = pipe; task.standardError = pipe
                do {
                    try task.run()
                    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                    task.waitUntilExit()
                    let text = String(decoding: bytes.prefix(65_536), as: UTF8.self)
                    return task.terminationStatus == 0 && text.contains("state = running")
                        ? "Apple timed is running. This is a potential clock-owner conflict; no ownership has been transferred."
                        : "Apple timed ownership is unknown. Verify Network Time and other time daemons before granting control."
                } catch { return "Time-service check failed: " + error.localizedDescription }
            }.value
            operatingSystemTimeService = status; serviceCheckInProgress = false
        }
        #endif
    }

    func export(snapshot: TimeCardDeviceSnapshot?) throws -> Data {
        struct Record: Encodable {
            let schemaVersion = 1
            let exportedAt = Date()
            let serviceID: String?
            let driverABI: UInt32?
            let sessionRunning: Bool
            let receiver: ReceiverTimeAssessment
            let receivedBytes: Int
            let transmittedPollBytes: Int
            let badFrames: Int
            let uartErrorWindows: Int
            let discardedBytes: Int
            let systemTimeService: String
            let phcEpochAssociated = false
            let systemClockWriterInstalled = false
            let clockWrites = 0
            let events: [TimeSyncEvent]
        }
        let record = Record(serviceID: descriptor.map { String($0.id) }, driverABI: snapshot?.abiVersion, sessionRunning: running && !stopping,
            receiver: running && !stopping ? acquisition.assessment(at: TimeSyncMonotonic.now()) : ReceiverTimeEvidence().assessment(at: TimeSyncMonotonic.now()), receivedBytes: receivedBytes, transmittedPollBytes: transmittedBytes,
            badFrames: badFrames, uartErrorWindows: uartErrors, discardedBytes: discardedBytes, systemTimeService: operatingSystemTimeService, events: events)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(record)
    }
}
