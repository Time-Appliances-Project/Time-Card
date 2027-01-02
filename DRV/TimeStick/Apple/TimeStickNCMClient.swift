import Foundation

/// One foreground workspace owns this controller. It never starts PTP during discovery or reconnect.
@MainActor final class TimeStickNCMClient {
    private let transport: TimeStickNCMDatagram
    private let expectedMAC: [UInt8]
    private let nonce: UInt32
    private let now: () -> TimeInterval
    private let tick: () async -> Void
    private let automaticPolling: Bool
    private var requestID: UInt32 = 0, controlRequestID: UInt32 = 0
    private var controlOperation: UInt8 = 0
    private var control: TimeStickMIDIControl?
    private var controlArrival: TimeInterval?
    private var lastTelemetrySequence: UInt32?
    private var telemetryArrival: TimeInterval?
    private var telemetry: TimeStickMIDITelemetry?
    private var journal = TimeStickMIDIJournal()
    private var busy = false, foreground = false, connected = true
    private(set) var mayOwnRun = false
    private var generation: UInt32 = 0
    private var renewAt: TimeInterval?
    private var task: Task<Void, Never>?
    private var closingTask: Task<Void, Never>?
    private var intent: UInt64 = 0
    private var errorMessage: String?
    private var rejectedDatagrams = 0, frames = 0

    init(transport: TimeStickNCMDatagram, expectedMAC: [UInt8],
         nonce: UInt32 = UInt32.random(in: 1...UInt32.max), automaticPolling: Bool = true,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         tick: @escaping () async -> Void = {
             // Once submitted, a request retains its bounded ACK window even if the caller is cancelled.
             await withCheckedContinuation { continuation in
                 DispatchQueue.main.asyncAfter(deadline: .now()+0.02) { continuation.resume() }
             }
         }) throws {
        guard nonce != 0, expectedMAC.count == 6, expectedMAC[0]&1 == 0,
              expectedMAC.contains(where: { $0 != 0 }) else { throw TimeStickNCMError("Select an exact Time Stick board MAC address.") }
        self.transport = transport; self.expectedMAC = expectedMAC; self.nonce = nonce
        self.automaticPolling = automaticPolling; self.now = now; self.tick = tick
    }

    /// Integration must call this when the owning workspace loses foreground status.
    /// Background cleanup closes the socket after attempting Stop. Returning to the app never restarts PTP.
    func setForeground(_ value: Bool) async {
        if value { if connected && closingTask == nil { foreground = true }; return }
        await close()
    }
    func identify() async throws -> [String: Any] {
        _ = try await command(1)
        startPolling()
        return snapshot()
    }
    func start() async throws -> [String: Any] {
        let revision = intent
        _ = try await command(2)
        if foreground && revision == intent && closingTask == nil { startPolling() }
        return snapshot()
    }
    func stop() async throws -> [String: Any] {
        intent &+= 1
        let pending = cancelPolling()
        await pending?.value
        _ = try await command(3)
        if foreground { startPolling() }
        return snapshot()
    }
    func close() async {
        if let closingTask { await closingTask.value; return }
        guard connected else { return }
        foreground = false; intent &+= 1
        let pending = cancelPolling()
        let cleanup = Task { @MainActor in
            await pending?.value
            do {
                try await self.waitForLane()
                if self.mayOwnRun { _ = try await self.command(3, duringClose: true) }
            } catch {
                self.errorMessage = "PTP Stop was not confirmed. The device's 15-second lease is the fallback. \(error.localizedDescription)"
            }
            self.transport.close(); self.connected = false
        }
        closingTask = cleanup
        await cleanup.value
        closingTask = nil
    }
    private func cancelPolling() -> Task<Void, Never>? {
        let pending = task; task = nil; renewAt = nil; pending?.cancel(); return pending
    }
    private func startPolling() {
        guard automaticPolling, task == nil, connected, foreground, closingTask == nil, !Task.isCancelled else { return }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.foreground, self.closingTask == nil else { return }
                do { try await self.serviceOnce() }
                catch {
                    guard !Task.isCancelled, self.connected, self.closingTask == nil else { return }
                    self.errorMessage = "Timing service interrupted: \(error.localizedDescription)"
                    self.renewAt = nil
                    if self.mayOwnRun {
                        do { _ = try await self.command(3) }
                        catch { self.errorMessage = "PTP Stop was not confirmed. The device's 15-second lease is the fallback. \(error.localizedDescription)" }
                    }
                    self.task = nil
                    return
                }
            }
        }
    }
    /// The same serialized path is used by the polling task and deterministic offline tests.
    func serviceOnce() async throws {
        guard connected, foreground, closingTask == nil else { throw TimeStickNCMError("The timing workspace is not active.") }
        if let renewAt, mayOwnRun, now() >= renewAt {
            _ = try await command(4)
        }
        try await queryStatus()
    }
    private func waitForLane() async throws {
        for _ in 0..<200 {
            if !busy { return }
            await tick()
        }
        throw TimeStickNCMError("The preceding timing request has not completed.")
    }
    private func nextRequest() throws -> UInt32 {
        guard requestID < UInt32.max else { throw TimeStickNCMError("Reconnect to begin a new timing command session.") }
        requestID += 1; return requestID
    }
    private func command(_ operation: UInt8, duringClose: Bool = false) async throws -> TimeStickMIDIControl {
        let revision = intent
        try await waitForLane()
        guard connected, revision == intent, operation == 3 || !Task.isCancelled,
              duringClose || (closingTask == nil && (foreground || operation == 3)) else {
            throw TimeStickNCMError("The timing command was cancelled when its workspace closed.")
        }
        if operation == 2 {
            guard !mayOwnRun, let control, control.nonce == nonce, control.result == 0, control.continuousSupported,
                  [0,9].contains(control.bytes[10]), control.bytes[31] == 0, control.bytes[30] == 1,
                  control.uint(12) == 0, let controlArrival, now()-controlArrival < 2 else {
                throw TimeStickNCMError("Identify Time Stick and wait for a fresh, clean idle status before starting PTP.")
            }
        }
        if operation == 4 {
            guard mayOwnRun, generation != 0, renewAt != nil else { throw TimeStickNCMError("There is no owned continuous run to renew.") }
        }
        let id = try nextRequest()
        guard let raw = TimeStickMIDIControl.rawCommand(nonce: nonce, sequence: id, operation: operation,
            duration: operation == 2 ? 15 : 0, mac: expectedMAC, extended: operation == 1 || operation == 2 || operation == 4,
            generation: operation == 4 ? generation : 0) else { throw TimeStickNCMError("Invalid timing request.") }
        busy = true; defer { busy = false }
        if operation == 2 { mayOwnRun = true; errorMessage = nil }
        let response = try await exchange(TimeStickNCMEnvelope(operation: .control, response: false, nonce: nonce, requestID: id, payload: raw), retry: operation == 4)
        guard let ack = response.control, ack.nonce == nonce, ack.sequence == id,
              ack.operation == operation, ack.mac == expectedMAC else { throw TimeStickNCMError("The timing acknowledgment does not match this device and command.") }
        controlRequestID = id; controlOperation = operation; control = ack; controlArrival = now()
        guard ack.result == 0 else { throw TimeStickNCMError("Time Stick rejected the command (status \(ack.result), error \(ack.uint(12))).") }
        if operation == 2 || operation == 4 {
            guard ack.continuousSupported, ack.bytes[31] == 1, ack.uint(16) != 0,
                  ack.uint(12) == 0, ack.uint(20, 2) <= 15,
                  (operation == 2 ? [0,1,2] : [1,2]).contains(ack.bytes[10]),
                  operation == 2 || ack.uint(16) == generation else {
                throw TimeStickNCMError("The device did not confirm the owned continuous PTP generation. Stop and inspect its status.")
            }
            // Start accepts an armed phase0: the engine advances to phase1 on its
            // next poll. This acknowledgment is acceptance, not proof of synchronization.
            // Publish all run state before releasing the command lane, so a queued
            // STATUS request cannot observe a successful Start with generation zero.
            if operation == 2 {
                generation = ack.uint(16); lastTelemetrySequence = nil; telemetry = nil; telemetryArrival = nil
            }
            renewAt = foreground && revision == intent && closingTask == nil && !Task.isCancelled ? now()+3 : nil
        }
        if operation == 3 {
            guard ack.bytes[31] == 0, ack.bytes[30] == 1, [0,9].contains(ack.bytes[10]), ack.uint(12) == 0 else {
                throw TimeStickNCMError("PTP Stop did not confirm nominal clock and buffer cleanup.")
            }
            mayOwnRun = false; renewAt = nil
        }
        return ack
    }
    private func queryStatus() async throws {
        let revision = intent
        try await waitForLane()
        guard connected, foreground, closingTask == nil, revision == intent, controlRequestID != 0, !Task.isCancelled else {
            throw TimeStickNCMError("Identify the timing service in the active workspace first.")
        }
        let id = try nextRequest()
        busy = true; defer { busy = false }
        let response = try await exchange(TimeStickNCMEnvelope(operation: .status, response: false, nonce: nonce, requestID: id, payload: []), retry: false)
        guard let ack = response.control, let row = response.telemetry,
              ack.nonce == nonce, ack.sequence == controlRequestID, ack.operation == controlOperation,
              ack.mac == expectedMAC, Array(row.bytes[4..<10]) == expectedMAC, row.bytes[11] == 42 else {
            throw TimeStickNCMError("Timing status belongs to a different device or command owner.")
        }
        if mayOwnRun {
            guard generation != 0, ack.uint(16) == generation, ack.bytes[31] == 1, ack.result == 0 else {
                throw TimeStickNCMError("The device no longer confirms the owned PTP run.")
            }
        }
        control = ack; controlArrival = now()
        guard row.uint(12,4) == UInt64(ack.uint(16)) else { throw TimeStickNCMError("Timing telemetry has an unexpected run generation.") }
        // A response to a fresh query may repeat the previous telemetry sample.
        // Such responses update status, never the timing freshness or sample count.
        if let lastTelemetrySequence {
            let forward = row.sequence &- lastTelemetrySequence
            guard forward != 0, forward < 0x80000000 else { return }
        }
        if row.flags == 31 {
            guard mayOwnRun, generation != 0, row.uint(12,4) == UInt64(generation) else { return }
        }
        lastTelemetrySequence = row.sequence; telemetry = row; telemetryArrival = now(); frames += 1
        journal.receive(row, at: now())
    }
    private func exchange(_ request: TimeStickNCMEnvelope, retry: Bool) async throws -> TimeStickNCMEnvelope {
        guard let wire = request.encoded() else { throw TimeStickNCMError("Invalid timing envelope.") }
        try transport.send(wire)
        let deadline = now()+1.5
        for round in 0..<75 {
            for _ in 0..<32 {
                if now() >= deadline { break }
                guard let bytes = try transport.receive() else { break }
                guard let response = TimeStickNCMEnvelope.decode(bytes), response.response,
                      response.operation == request.operation, response.nonce == nonce,
                      response.requestID == request.requestID else { rejectedDatagrams += 1; continue }
                // Ignore unrelated/invalid payloads without letting them complete a pending request.
                guard let ack = response.control, ack.mac == expectedMAC,
                      request.operation != .control || (ack.nonce == nonce && ack.sequence == request.requestID && ack.operation == request.payload[8]),
                      request.operation != .status || response.telemetry != nil else { rejectedDatagrams += 1; continue }
                return response
            }
            if now() >= deadline { break }
            if retry && round == 36 { try transport.send(wire) }
            await tick()
        }
        if request.operation == .control && request.payload[8] == 1 {
            throw TimeStickNCMError("Identify timed out: no matching response. This read-only request did not start PTP or change the clock.")
        }
        if request.operation == .status && !mayOwnRun {
            throw TimeStickNCMError("Timing status timed out: no matching response from the identified device.")
        }
        throw TimeStickNCMError("No matching timing acknowledgment. Hardware state is uncertain; the 15-second lease is the fallback.")
    }
    func snapshot() -> [String: Any] {
        var value = journal.metadata(now: now())
        value.merge(["connected": connected, "foreground": foreground, "commandBusy": busy,
            "transport": "IPv4 USB Ethernet", "mac": expectedMAC.map { String(format: "%02x", $0) }.joined(separator: ":"),
            "mayOwnActiveRun": mayOwnRun, "continuousRun": mayOwnRun && renewAt != nil,
            "frames": frames, "rejectedDatagrams": rejectedDatagrams, "exchanges": journal.recentExchanges(limit: 600),
            "receiving": connected && controlArrival.map { now()-$0 < 2 } == true,
            "sourceName": "Time Stick · USB Ethernet", "records": telemetry.map { [$0.dictionary] } ?? [],
            "commandsSupported": control != nil, "commandPortAvailable": connected,
            "continuousNegotiated": control?.continuousSupported == true, "reportAvailable": journal.uniqueCount > 0]) { _, new in new }
        if let control { value["control"] = control.dictionary }
        if let controlArrival { value["statusAgeSeconds"] = max(0, now()-controlArrival); value["controlAgeSeconds"] = max(0, now()-controlArrival) }
        if let telemetry { value["telemetry"] = telemetry.dictionary }
        if let telemetryArrival { value["telemetryAgeSeconds"] = max(0, now()-telemetryArrival) }
        if let errorMessage { value["error"] = errorMessage; value["renewalError"] = errorMessage; if !connected && mayOwnRun { value["shutdownError"] = errorMessage } }
        return value
    }
    func report() -> [String: Any] {
        var value = journal.report(frames: frames, connected: connected, source: nil, now: now())
        value["transport"] = "IPv4 USB Ethernet"; value["commandsSupported"] = control != nil
        value["hardwareShutdownVerified"] = !mayOwnRun && control?.operation == 3 && control?.bytes[30] == 1
        value["mac"] = expectedMAC.map { String(format: "%02x", $0) }.joined(separator: ":")
        return value
    }
}
