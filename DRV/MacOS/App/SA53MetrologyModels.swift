/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Combine

@MainActor final class PrecisionObservatory: ObservableObject {
    @Published private(set) var record: PhaseRecord?
    @Published private(set) var report: MetrologyReport?
    @Published private(set) var capturing = false
    @Published var message = "Start a read-only SA53 capture or import a uniformly sampled phase record."
    @Published private(set) var imported = false
    private var serviceID: UInt64?
    private var signature: String?
    private var firstReceipt: Double?
    private var lastSnapshot: Date?

    func start(serviceID: UInt64) {
        self.serviceID = serviceID; signature = nil; firstReceipt = nil; lastSnapshot = nil
        record = nil; report = nil; imported = false; capturing = true
        message = "Acquiring SA53 identity, reference state and phase. No oscillator settings are changed."
    }

    func stop(_ reason: String = "Capture stopped. The current record is retained.") {
        guard capturing else { return }
        capturing = false; message = reason
    }

    func receive(_ snapshot: SA53Snapshot?, receiptUptime: Double = ProcessInfo.processInfo.systemUptime) {
        guard capturing else { return }
        guard let snapshot else { stop("Capture stopped: SA53 telemetry became unavailable. Retained data is historical."); return }
        guard snapshot.serviceID == serviceID else { stop("Capture stopped: Time Card changed."); return }
        guard lastSnapshot != snapshot.capturedAt else { return }
        if let reason = SA53PhaseEvidence.rejection(snapshot) { stop("Capture stopped: " + reason); return }
        let currentSignature = SA53PhaseEvidence.signature(snapshot)
        if let signature, signature != currentSignature {
            stop("Capture stopped: oscillator configuration or PPS reference changed. Start a new record."); return
        }
        let now = receiptUptime
        guard now.isFinite, now >= 0 else { stop("Capture stopped: invalid monotonic receipt time."); return }
        if firstReceipt == nil { firstReceipt = now }
        let elapsed = now - firstReceipt!
        if let last = record?.observations.last,
           elapsed <= last.elapsedSeconds || elapsed - last.elapsedSeconds > 30 {
            stop("Capture stopped: host polling gap exceeded 30 seconds or timing was discontinuous. No samples were interpolated."); return
        }
        signature = currentSignature; lastSnapshot = snapshot.capturedAt
        if record == nil {
            record = PhaseRecord(origin: .sa53HostPolled, label: "SA53 host-polled phase diagnostics",
                reference: "SA53 phase relative to selected PPS. In-loop when disciplining. " + currentSignature,
                capturedAt: snapshot.capturedAt, sampleIntervalSeconds: nil, observations: [])
        }
        let temperature = snapshot.number("Temperature").map { $0 / 1000 }
        record?.observations.append(PhaseObservation(elapsedSeconds: elapsed, phaseNanoseconds: snapshot.number("Phase")!,
            temperatureCelsius: temperature.flatMap { (-100...200).contains($0) ? $0 : nil },
            digitalTuningPartsPerQuadrillion: snapshot.number("DigitalTuning")))
        if let record, record.observations.count >= 2 {
            do { report = try TimingMetrology.analyze(record) }
            catch { stop("Capture stopped: " + error.localizedDescription); return }
        }
        message = "Capturing read-only SA53 diagnostics. Host receipt times are monotonic, but phase and temperature are sequential serial queries."
        if record?.observations.count == PhaseRecord.maximumSamples { stop("Capture complete: 8192 observations retained. Export before starting a new record.") }
    }

    func load(_ record: PhaseRecord, imported: Bool) throws {
        let analysis = try TimingMetrology.analyze(record)
        capturing = false; self.record = record; report = analysis; self.imported = imported
        message = imported ? "Imported record. Source and sampling declarations are supplied by the file, not independently verified."
            : "Synthetic verification data only. No hardware measurements are represented."
    }
}

enum SA53PhaseEvidence {
    static let configurationKeys = ["serial?", "PpsSource", "Disciplining", "PhaseMetering", "PpsOffset",
        "CableDelay", "TauPps0", "TauPps1", "DigitalTuning", "PhaseLimit"]

    static func rejection(_ snapshot: SA53Snapshot) -> String? {
        guard snapshot.isSA5x else { return "SA5x identity is not confirmed." }
        guard snapshot.boolean("PpsInDetected") == true else { return "SA53 PPS input is absent or unconfirmed." }
        guard snapshot.boolean("JamSyncing") == false else { return "SA53 is jam syncing, or its jam-sync state is unavailable." }
        guard snapshot.boolean("Locked") == true else { return "SA53 physics lock is absent or unconfirmed." }
        guard snapshot.boolean("Disciplining") == true || snapshot.boolean("PhaseMetering") == true else {
            return "SA53 phase metering and disciplining are not enabled."
        }
        guard let alarm = snapshot.integer("Alarms"), alarm == 0 else { return "SA53 reports alarms, or its alarm state is unavailable." }
        guard let phase = snapshot.number("Phase"), abs(phase) <= 1e12 else { return "SA53 phase is missing or out of range." }
        guard configurationKeys.allSatisfy({ snapshot.values[$0] != nil }) else { return "SA53 reference/configuration metadata is incomplete." }
        return nil
    }

    static func signature(_ snapshot: SA53Snapshot) -> String {
        // The internal disciplining loop updates DigitalTuning continuously.
        // Preserve it per observation, not as a constant configuration setting.
        // In metering-only mode it is a fixed control, so changes stop capture.
        let fixedKeys = configurationKeys.filter { $0 != "DigitalTuning" || snapshot.boolean("Disciplining") != true }
        return ([String(snapshot.serviceID)] + fixedKeys.map { $0 + "=" + (snapshot.values[$0] ?? "unknown") }).joined(separator: "; ")
    }
}
