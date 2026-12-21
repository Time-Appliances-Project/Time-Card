/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@MainActor @main enum TimingMetrologyTests {
    static func near(_ actual: Double, _ expected: Double, _ message: String, absolute: Double = 1e-20) {
        precondition(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * 1e-10),
                     "\(message): \(actual) != \(expected)")
    }
    static func record(_ x: [Double], dt: Double = 1) -> PhaseRecord {
        PhaseRecord(origin: .uniformMeasurement, label: "Analytic test", reference: "Test reference", capturedAt: Date(timeIntervalSince1970: 0),
            sampleIntervalSeconds: dt, observations: x.enumerated().map { .init(elapsedSeconds: Double($0.offset) * dt, phaseNanoseconds: $0.element) })
    }
    static func reject(_ record: PhaseRecord) {
        do { try record.validate(); preconditionFailure("Invalid record accepted") } catch { }
    }
    static func main() throws {
        let flat = try TimingMetrology.analyze(record(Array(repeating: 12, count: 32)))
        near(flat.summary.meanNanoseconds, 12, "constant mean")
        near(flat.summary.rmsNanoseconds, 12, "absolute RMS")
        near(flat.summary.dynamicRMSNanoseconds, 0, "dynamic RMS")
        precondition(flat.estimates.allSatisfy { $0.value == 0 && $0.termCount >= 3 })

        let linear = try TimingMetrology.analyze(record((0..<32).map { 10 + Double($0) * 3 }, dt: 2))
        near(linear.summary.slopeNanosecondsPerSecond, 1.5, "phase slope ns/s")
        near(linear.summary.interceptNanoseconds, 10, "phase intercept")
        near(linear.summary.detrendedRMSNanoseconds, 0, "detrended linear")
        for estimate in linear.estimates {
            let expected = estimate.metric == .mtie || estimate.metric == .tieRMS ? Double(estimate.averagingFactor) * 3 : 0
            near(estimate.value, expected, "linear \(estimate.id)")
        }
        let quadratic = try TimingMetrology.analyze(record((0..<64).map { Double($0 * $0) }))
        for value in quadratic.estimates where value.metric == .hdev { near(value.value, 0, "HDEV rejects linear frequency drift") }
        for value in quadratic.estimates where value.metric == .adev {
            near(value.value, sqrt(2) * Double(value.averagingFactor) * 1e-9, "quadratic ADEV")
        }
        let alternating = try TimingMetrology.analyze(record((0..<32).map { $0.isMultiple(of: 2) ? 1 : -1 }))
        near(alternating.estimates.first { $0.metric == .adev }!.value, sqrt(8) * 1e-9, "alternating ADEV")
        near(alternating.estimates.first { $0.metric == .mdev }!.value, sqrt(8) * 1e-9, "m=1 MDEV equals ADEV")

        // Compare the optimized sliding sums and deques to direct definitions on
        // a deterministic nontrivial signal, across every emitted tau and metric.
        let x: [Double] = (0..<97).map { (index: Int) -> Double in
            let integer: Int = index * 71 + index * index * 13
            return Double(integer % 127 - 63)
        }
        let dt = 0.25
        let general = try TimingMetrology.analyze(record(x, dt: dt))
        for estimate in general.estimates {
            let m = estimate.averagingFactor, n = x.count
            let tau = Double(m) * dt
            var values: [Double] = []
            var expected: Double
            switch estimate.metric {
            case .adev:
                values = (0..<(n - 2 * m)).map { x[$0 + 2 * m] - 2 * x[$0 + m] + x[$0] }
                expected = sqrt(values.map { $0 * $0 }.reduce(0, +) / Double(values.count) / 2) / tau * 1e-9
            case .mdev, .tdev:
                for j in 0..<(n - 3 * m + 1) {
                    var sum = 0.0
                    for i in j..<(j + m) { sum += x[i + 2 * m] - 2 * x[i + m] + x[i] }
                    values.append(sum)
                }
                expected = sqrt(values.map { $0 * $0 }.reduce(0, +) / Double(values.count) / 2) / (Double(m) * tau) * 1e-9
                if estimate.metric == .tdev { expected *= tau * 1e9 / sqrt(3) }
            case .hdev:
                values = (0..<(n - 3 * m)).map { x[$0 + 3 * m] - 3 * x[$0 + 2 * m] + 3 * x[$0 + m] - x[$0] }
                expected = sqrt(values.map { $0 * $0 }.reduce(0, +) / Double(values.count) / 6) / tau * 1e-9
            case .mtie:
                values = (0..<(n - m)).map { start in
                    let window = x[start...(start + m)]
                    return window.max()! - window.min()!
                }
                expected = values.max()!
            case .tieRMS:
                values = (0..<(n - m)).map { x[$0 + m] - x[$0] }
                expected = sqrt(values.map { $0 * $0 }.reduce(0, +) / Double(values.count))
            }
            near(estimate.value, expected, "direct reference \(estimate.id)")
            precondition(estimate.termCount == values.count)
            precondition(estimate.unit == (estimate.metric.frequency ? "fractional frequency" : "ns"))
        }

        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoded = try PhaseRecord.decode(encoder.encode(general.record))
        precondition(decoded.observations.count == 97 && decoded.origin == .uniformMeasurement)
        var host = general.record; host.origin = .sa53HostPolled; host.sampleIntervalSeconds = nil
        let hostReport = try TimingMetrology.analyze(host)
        precondition(hostReport.estimates.isEmpty)
        let hostAgain = try PhaseRecord.decode(encoder.encode(host))
        let reloadedHostReport = try TimingMetrology.analyze(hostAgain)
        precondition(reloadedHostReport.estimates.isEmpty)
        host.sampleIntervalSeconds = dt; reject(host)
        for interval in [0, -1, Double.nan, .infinity, 1e-9, 1e9] { var bad = general.record; bad.sampleIntervalSeconds = interval; reject(bad) }
        for phase in [Double.nan, .infinity, 1e13] { reject(record([1, phase, 3])) }
        for count in [0, 1, 8193] { reject(record(Array(repeating: 0, count: count))) }
        var bad = general.record; bad.schemaVersion = 2; reject(bad)
        bad = general.record; bad.reference = ""; reject(bad)
        bad = general.record; bad.observations.remove(at: 5); reject(bad)
        bad = general.record; bad.observations.swapAt(4, 5); reject(bad)
        bad = general.record; bad.observations[4] = bad.observations[3]; reject(bad)
        do { _ = try PhaseRecord.decode(Data(repeating: 32, count: PhaseRecord.maximumFileBytes + 1)); preconditionFailure("Oversize accepted") } catch { }
        do { _ = try PhaseRecord.decode(Data("{}".utf8)); preconditionFailure("Incomplete JSON accepted") } catch { }
        let short = try TimingMetrology.analyze(record([1, 2]))
        precondition(short.estimates.isEmpty)
        let maximum = try TimingMetrology.analyze(record((0..<8192).map { sin(Double($0)) }))
        precondition(maximum.estimates.allSatisfy { $0.value.isFinite })

        var thermal = record((0..<16).map { 2 * Double($0) + 7 })
        thermal.observations = thermal.observations.enumerated().map {
            .init(elapsedSeconds: $0.element.elapsedSeconds, phaseNanoseconds: $0.element.phaseNanoseconds, temperatureCelsius: Double($0.offset))
        }
        let correlation = try TimingMetrology.analyze(thermal).summary.thermalCorrelation!
        near(correlation.pearsonR, 1, "thermal r"); near(correlation.phaseSlopeNanosecondsPerCelsius, 2, "thermal slope")
        precondition(flat.summary.thermalCorrelation == nil)

        var values = Dictionary(uniqueKeysWithValues: SA53PhaseEvidence.configurationKeys.map { ($0, "0") })
        values.merge(["device?": "MAC-SA53", "PpsInDetected": "1", "JamSyncing": "0", "Locked": "1", "Disciplining": "1", "Alarms": "0", "Phase": "42"]) { _, rhs in rhs }
        func snapshot(_ fields: [String: String]) -> SA53Snapshot { .init(capturedAt: Date(), serviceID: 7, values: fields, warnings: []) }
        precondition(SA53PhaseEvidence.rejection(snapshot(values)) == nil)
        for (key, value) in [("PpsInDetected", "0"), ("JamSyncing", "1"), ("Locked", "0"), ("Alarms", "131072"), ("Alarms", "65536"), ("Phase", "nan"), ("device?", "unknown")] {
            var changed = values; changed[key] = value
            precondition(SA53PhaseEvidence.rejection(snapshot(changed)) != nil)
        }
        for key in SA53PhaseEvidence.configurationKeys {
            var missing = values; missing.removeValue(forKey: key)
            precondition(SA53PhaseEvidence.rejection(snapshot(missing)) != nil)
            var changed = values; changed[key] = "2"
            if key == "DigitalTuning" {
                precondition(SA53PhaseEvidence.signature(snapshot(values)) == SA53PhaseEvidence.signature(snapshot(changed)))
                var metering = values; metering["Disciplining"] = "0"; metering["PhaseMetering"] = "1"
                changed = metering; changed[key] = "2"
                precondition(SA53PhaseEvidence.signature(snapshot(metering)) != SA53PhaseEvidence.signature(snapshot(changed)))
            } else {
                precondition(SA53PhaseEvidence.signature(snapshot(values)) != SA53PhaseEvidence.signature(snapshot(changed)))
            }
        }
        let verification = try TimingMetrology.analyze(.verification())
        precondition(verification.record.origin == .syntheticVerification)
        let capture = PrecisionObservatory()
        func receipt(_ time: Double, service: UInt64 = 7, fields: [String: String]? = nil) -> SA53Snapshot {
            .init(capturedAt: Date(timeIntervalSince1970: time), serviceID: service, values: fields ?? values, warnings: [])
        }
        capture.start(serviceID: 7)
        capture.receive(receipt(1), receiptUptime: 100)
        precondition(capture.capturing && capture.record?.observations.count == 1 && capture.report == nil)
        capture.receive(receipt(1), receiptUptime: 101)
        precondition(capture.record?.observations.count == 1) // Duplicate publication is not a new measurement.
        capture.receive(receipt(2), receiptUptime: 105.1)
        precondition(capture.report?.estimates.isEmpty == true && capture.record?.origin == .sa53HostPolled)
        near(capture.record!.observations.last!.elapsedSeconds, 5.1, "monotonic receipt timing", absolute: 1e-12)
        var tuningUpdate = values; tuningUpdate["DigitalTuning"] = "-267811"
        capture.receive(receipt(2.5, fields: tuningUpdate), receiptUptime: 107)
        precondition(capture.capturing && capture.record?.observations.last?.digitalTuningPartsPerQuadrillion == -267811)
        capture.receive(receipt(3), receiptUptime: 140)
        precondition(!capture.capturing && capture.record?.observations.count == 3) // Gap retains historical data, no interpolation.
        capture.start(serviceID: 7)
        capture.receive(receipt(4), receiptUptime: 150)
        var changed = values; changed["PpsSource"] = "1"
        capture.receive(receipt(5, fields: changed), receiptUptime: 155)
        precondition(!capture.capturing && capture.record?.observations.count == 1)
        capture.start(serviceID: 7); capture.receive(receipt(6, service: 8), receiptUptime: 160)
        precondition(!capture.capturing && capture.record == nil)
        capture.start(serviceID: 7); capture.receive(nil)
        precondition(!capture.capturing)
        capture.start(serviceID: 7); capture.receive(receipt(7), receiptUptime: .nan)
        precondition(!capture.capturing)
        try capture.load(.verification(), imported: false)
        let retained = capture.record!.observations.count
        do { try capture.load(record([1]), imported: true); preconditionFailure("Invalid import replaced record") } catch { }
        precondition(capture.record!.observations.count == retained && !capture.capturing)
        print("Metrology tests passed: six NIST estimators, analytic and direct-reference fixtures, units, counts, zero values, bounded imports, gaps, provenance round-trip, thermal gates and SA53 evidence gates.")
    }
}
