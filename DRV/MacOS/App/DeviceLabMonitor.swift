/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@MainActor final class DeviceLabMonitor: ObservableObject {
    @Published private(set) var atomic: SA53Snapshot?
    @Published private(set) var atomicHistory: [SA53Snapshot] = []
    @Published private(set) var atomicBusy = false
    @Published private(set) var atomicPollingMessage = "Automatic SA53 refresh starts when the Atomic Clock page is open."
    @Published private(set) var atomicMessage = "Refresh to identify the oscillator on the MAC UART."
    @Published private(set) var motionSamples: [MotionSample] = []
    @Published private(set) var motionRunning = false
    @Published private(set) var motionBusy = false
    @Published private(set) var automaticMotionEnabled = AutomaticMotionPolicy.enabled(in: .standard)
    @Published private(set) var motionMessage = "Waiting to start automatic IMU readings."
    @Published private(set) var supportsMotion = false
    @Published private(set) var supportsAtomic = false
    private var descriptor: TimeCardServiceDescriptor?
    private weak var monitor: TimeCardMonitor?
    private var motionTask: Task<Void, Never>?
    private var motionPolicy = AutomaticMotionPolicy()
    private var atomicRefreshPolicy = SA53RefreshPolicy()
    private var generation: UInt64 = 0
    private var externallyPaused = false

    deinit { motionTask?.cancel() }

    func bind(_ monitor: TimeCardMonitor) {
        self.monitor = monitor
        let selected = monitor.state == .connected ? monitor.services.first { $0.id == monitor.selectedServiceID } : nil
        if selected?.id != descriptor?.id {
            motionTask?.cancel(); motionTask = nil
            motionPolicy.reset()
            externallyPaused = false
            atomicRefreshPolicy.reset()
            motionRunning = false
            generation &+= 1
            motionBusy = false
            atomic = nil; atomicHistory.removeAll(); motionSamples.removeAll()
            atomicMessage = "Refresh to identify the selected card's oscillator."
        }
        descriptor = selected
        supportsAtomic = selected != nil && [1, 2, 6].contains(monitor.snapshot?.boardProfile ?? 0) && (monitor.snapshot?.abiVersion ?? 0) >= 9 && (monitor.snapshot?.capabilities ?? 0) & (1 << 8) != 0
        supportsMotion = selected != nil && (monitor.snapshot?.abiVersion ?? 0) >= 11 && (monitor.snapshot?.capabilities ?? 0) & (1 << 11) != 0
        if selected != nil && motionTask == nil {
            let token = generation
            motionTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.updateAutomaticMotion(generation: token)
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                }
            }
        }
        if selected == nil { motionMessage = "Waiting for a connected Time Card." }
    }
    @discardableResult func refreshAtomic() -> Bool {
        performAtomic("SA53 telemetry refreshed") { try $0.refresh() }
    }
    func pollAtomicIfNeeded(enabled: Bool, reviewing: Bool) {
        guard enabled else { atomicPollingMessage = "Automatic refresh off. Saved across app restarts."; return }
        guard supportsAtomic, let monitor else { atomicPollingMessage = "Waiting for a supported connected card."; return }
        guard !monitor.externalIOBusy else { atomicPollingMessage = "Another Time Card process owns I/O. SA53 polling is paused."; return }
        guard !reviewing else { atomicPollingMessage = "Automatic refresh paused while reviewing a change."; return }
        let receiving = monitor.timeReferenceSessionInProgress || monitor.uartCaptureInProgress ||
            monitor.nativeSerialSessionInProgress || monitor.serialCaptureInProgress
        guard !receiving else {
            atomicPollingMessage = "SA53 refresh paused during serial reception; it resumes after Stop."
            return
        }
        guard !atomicBusy else { atomicPollingMessage = "Reading a bounded SA53 snapshot…"; return }
        let now = ProcessInfo.processInfo.systemUptime
        if now < atomicRefreshPolicy.nextAttempt {
            atomicPollingMessage = "Next read in \(Int(ceil(atomicRefreshPolicy.nextAttempt - now))) s. Polling stops when you leave this page."
            return
        }
        guard atomicRefreshPolicy.mayAttempt(enabled: enabled, supported: supportsAtomic,
            busy: monitor.commandInProgress || monitor.i2cOperationInProgress, reviewing: reviewing, at: now),
              refreshAtomic() else {
            atomicPollingMessage = "Waiting for the current card operation to finish."
            return
        }
        atomicPollingMessage = "Reading a bounded SA53 snapshot…"
    }
    func setAtomic(_ parameter: String, value: Int64, baseline: SA53Snapshot) {
        performAtomic(parameter + " operation completed; inspect readback") { try $0.set(parameter, value: value, baseline: baseline) }
    }
    func atomicAction(_ action: SA53Client.Action, baseline: SA53Snapshot) {
        performAtomic(action.rawValue + " acknowledged; inspect refreshed telemetry") { try $0.action(action, baseline: baseline) }
    }
    @discardableResult private func performAtomic(_ description: String, operation: @escaping @Sendable (SA53Client) throws -> SA53Snapshot) -> Bool {
        guard !atomicBusy, supportsAtomic, let descriptor, let monitor,
              monitor.beginPeripheralOperation() else {
            atomicMessage = "Connect a supported card and wait for other operations or captures to finish."
            return false
        }
        atomicBusy = true; atomicMessage = "Communicating with SA53..."
        let generation = generation
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try operation(SA53Client(descriptor: descriptor)) } }.value
            atomicBusy = false
            var failed = false
            if generation == self.generation {
                switch result {
                case .success(let snapshot):
                    atomic = snapshot; atomicHistory.append(snapshot)
                    if atomicHistory.count > 120 { atomicHistory.removeFirst(atomicHistory.count - 120) }
                    atomicMessage = description + (snapshot.warnings.isEmpty ? "." : ". Some telemetry is unavailable; see warnings.")
                case .failure(let error): atomic = nil; atomicMessage = error.localizedDescription; failed = true
                }
                atomicRefreshPolicy.finished(success: !failed, at: ProcessInfo.processInfo.systemUptime)
            } else { atomicMessage = "Card changed during SA53 operation. Refresh before another action."; failed = true }
            monitor.endPeripheralOperation(atomicMessage, failed: failed)
        }
        return true
    }

    func setAutomaticMotionEnabled(_ enabled: Bool) {
        automaticMotionEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: AutomaticMotionPolicy.preferenceKey)
        motionPolicy.retryNow()
        if !enabled { motionRunning = false }
        motionMessage = enabled ? "Waiting to start automatic IMU readings."
            : "Automatic IMU readings off. Sensor stop will run when the card is idle."
    }

    func startMotion() { setAutomaticMotionEnabled(true) }
    func stopMotion() { setAutomaticMotionEnabled(false) }

    private func updateAutomaticMotion(generation token: UInt64) async {
        guard token == generation, !Task.isCancelled, let monitor, let descriptor else { return }
        if monitor.externalIOBusy || TimeCardIOLease.externallyBusy(service: descriptor.id) {
            if !externallyPaused { motionPolicy.ownershipInterrupted(); externallyPaused = true }
            motionRunning = false; motionMessage = "Another Time Card process owns I/O. IMU acquisition resumes after release."
            return
        }
        externallyPaused = false
        guard supportsMotion else {
            motionRunning = false
            motionMessage = "Automatic IMU readings are unavailable for this driver or board profile."
            return
        }
        let receiving = monitor.timeReferenceSessionInProgress || monitor.uartCaptureInProgress ||
            monitor.nativeSerialSessionInProgress || monitor.serialCaptureInProgress
        if receiving {
            motionRunning = false
            motionMessage = automaticMotionEnabled
                ? "IMU paused during serial reception. Readings resume automatically when the session stops."
                : "Automatic IMU readings off. Sensor stop is deferred until reception ends."
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard let mode = motionPolicy.nextMode(enabled: automaticMotionEnabled,
                                               supported: supportsMotion, busy: false, now: now) else {
            if !automaticMotionEnabled && !motionPolicy.reportsRequested {
                motionMessage = "Automatic IMU readings off. History remains available for export."
            }
            return
        }
        guard monitor.beginMotionOperation(serviceID: descriptor.id) else {
            if !motionPolicy.configured || !automaticMotionEnabled { motionRunning = false }
            motionMessage = "IMU waiting for the current card operation to finish."
            return
        }
        motionPolicy.began(mode: mode)
        motionBusy = true
        if mode != 0 { motionMessage = mode == 1 ? "Starting sensor fusion reports..." : "Stopping motion reports..." }
        let result = await Task.detached(priority: .utility) {
            Result { try TimeCardClient.queryIMU(for: descriptor, mode: mode) }
        }.value
        // Always release this transaction's slot, even if its selection was invalidated.
        monitor.endMotionOperation()
        guard token == generation, !Task.isCancelled else { return }
        motionBusy = false
        let finished = ProcessInfo.processInfo.systemUptime
        switch result {
        case .success(let sample):
            motionPolicy.succeeded(mode: mode, hasReports: sample.reportCount > 0, now: finished)
            motionRunning = mode != 2 && automaticMotionEnabled && !monitor.timeReferenceSessionInProgress
            if mode == 2 {
                motionMessage = "Stopped. BNO08x reports disabled; BNO055 fusion mode is retained. History remains available for export."
            } else if motionRunning {
                acceptMotion(sample)
            }
            if mode != 0 {
                monitor.recordMotionEvent(mode == 1 ? "Automatic IMU reports enabled. No clock settings changed."
                        : "Automatic IMU reports stopped.")
            }
        case .failure(let error):
            motionPolicy.failed(now: finished)
            motionRunning = false
            motionMessage = "IMU operation failed; retrying in 30 seconds. " + error.localizedDescription
            monitor.recordMotionEvent(motionMessage, failed: true)
        }
    }

    private func acceptMotion(_ sample: MotionSample) {
        if sample.flags & (1 << 11) != 0 { motionSamples.removeAll() }
        if sample.reportCount > 0 {
            motionSamples.append(sample)
            if motionSamples.count > 300 { motionSamples.removeFirst(motionSamples.count - 300) }
        }
        let partial = sample.flags & (1 << 9) != 0
        motionMessage = sample.reportCount > 0
            ? "\(sample.sensorName): \(sample.reportCount) fresh reports. " + (partial ? "An incomplete packet was discarded." : "Mux restored.")
            : "Waiting for fresh sensor reports. Missing axes are not shown as zero."
    }
}
