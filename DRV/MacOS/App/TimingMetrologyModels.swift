/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

enum MetrologyError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}

struct PhaseObservation: Codable, Sendable {
    let elapsedSeconds: Double
    let phaseNanoseconds: Double
    var temperatureCelsius: Double? = nil
    var digitalTuningPartsPerQuadrillion: Double? = nil
}

/// Explicit provenance survives export/import. Host-polled data never acquires a
/// hardware sampling cadence merely by being saved and loaded again.
struct PhaseRecord: Codable, Sendable {
    enum Origin: String, Codable, Sendable {
        case sa53HostPolled, uniformMeasurement, syntheticVerification
    }
    var schemaVersion = 1
    var origin: Origin
    var label: String
    var reference: String
    var capturedAt: Date
    var sampleIntervalSeconds: Double?
    var observations: [PhaseObservation]
    static let maximumSamples = 8192
    static let maximumFileBytes = 8 * 1024 * 1024

    func validate() throws {
        guard schemaVersion == 1 else { throw MetrologyError.invalid("Unsupported phase-record schema.") }
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label.count <= 512, reference.count <= 2048, capturedAt.timeIntervalSince1970.isFinite else {
            throw MetrologyError.invalid("A bounded source label, reference description and capture date are required.")
        }
        guard (2...Self.maximumSamples).contains(observations.count) else {
            throw MetrologyError.invalid("A record needs 2...8192 observations.")
        }
        if origin == .sa53HostPolled {
            guard sampleIntervalSeconds == nil else {
                throw MetrologyError.invalid("Host-polled SA53 observations cannot declare a uniform hardware cadence.")
            }
        } else {
            guard let dt = sampleIntervalSeconds, dt.isFinite, (0.000001...86400).contains(dt) else {
                throw MetrologyError.invalid("Uniform records require a sample interval between 1 µs and 1 day.")
            }
        }
        var previous = -Double.infinity
        for (index, sample) in observations.enumerated() {
            guard sample.elapsedSeconds.isFinite, sample.elapsedSeconds >= 0,
                  sample.elapsedSeconds <= 1e9, sample.elapsedSeconds > previous,
                  sample.phaseNanoseconds.isFinite, abs(sample.phaseNanoseconds) <= 1e12 else {
                throw MetrologyError.invalid("Observations must be finite, bounded, and strictly chronological; missing samples cannot be removed to close gaps.")
            }
            if let temperature = sample.temperatureCelsius,
               !temperature.isFinite || !(-100...200).contains(temperature) {
                throw MetrologyError.invalid("Invalid temperature observation.")
            }
            if let tuning = sample.digitalTuningPartsPerQuadrillion,
               !tuning.isFinite || abs(tuning) > 20_000_000 {
                throw MetrologyError.invalid("Invalid SA53 digital-tuning observation.")
            }
            if index > 0, origin == .sa53HostPolled, sample.elapsedSeconds - previous < 1e-6 {
                throw MetrologyError.invalid("Host receipt times must be separated by at least 1 µs.")
            }
            if let dt = sampleIntervalSeconds {
                let expected = Double(index) * dt
                guard abs(sample.elapsedSeconds - expected) <= max(1e-9, dt * 1e-6) else {
                    throw MetrologyError.invalid("Uniform records must start at zero and contain every sample at the declared cadence. Gaps and resampling are not accepted.")
                }
            }
            previous = sample.elapsedSeconds
        }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumFileBytes else { throw MetrologyError.invalid("Phase records are limited to 8 MiB.") }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(Self.self, from: data)
        try record.validate()
        return record
    }

    static func verification() -> Self {
        Self(origin: .syntheticVerification, label: "Synthetic verification signal",
             reference: "Mathematical fixture only, not Time Card hardware or UTC", capturedAt: Date(),
             sampleIntervalSeconds: 1,
             observations: (0..<512).map { index in
                 let t = Double(index)
                 return PhaseObservation(elapsedSeconds: t, phaseNanoseconds:
                    20 + 0.08 * t + 4 * sin(t * 0.13) + (index.isMultiple(of: 2) ? 1 : -1))
             })
    }
}

struct PhaseSummary: Codable, Sendable {
    let count: Int
    let durationSeconds: Double
    let meanNanoseconds: Double
    let rmsNanoseconds: Double
    let dynamicRMSNanoseconds: Double
    let p95AbsoluteNanoseconds: Double
    let maximumAbsoluteNanoseconds: Double
    let peakToPeakNanoseconds: Double
    let slopeNanosecondsPerSecond: Double
    let interceptNanoseconds: Double
    let detrendedRMSNanoseconds: Double
    let minimumSpacingSeconds: Double
    let maximumSpacingSeconds: Double
    let thermalCorrelation: ThermalCorrelation?
}

struct ThermalCorrelation: Codable, Sendable {
    let pairedCount: Int
    let temperatureSpanCelsius: Double
    let phaseSlopeNanosecondsPerCelsius: Double
    let pearsonR: Double
}

struct StabilityEstimate: Codable, Identifiable, Sendable {
    enum Metric: String, Codable, CaseIterable, Sendable {
        case adev = "ADEV", mdev = "MDEV", hdev = "HDEV", tdev = "TDEV", mtie = "MTIE", tieRMS = "TIE RMS"
        var frequency: Bool { self == .adev || self == .mdev || self == .hdev }
    }
    let metric: Metric
    let averagingFactor: Int
    let tauSeconds: Double
    /// Fractional frequency for ADEV/MDEV/HDEV; nanoseconds for TDEV/MTIE/TIE RMS.
    let value: Double
    let unit: String
    let termCount: Int
    var id: String { metric.rawValue + "-" + String(averagingFactor) }
}

struct MetrologyReport: Encodable, Sendable {
    var schemaVersion = 1
    let record: PhaseRecord
    let summary: PhaseSummary
    let estimates: [StabilityEstimate]
    let method = "NIST SP 1065, equations 11, 14, 15, 20, 35, 37. Overlapping estimators, powers-of-two tau, minimum 3 terms. No detrending of stability inputs; no confidence intervals or compliance verdict."
}

enum TimingMetrology {
    static func analyze(_ record: PhaseRecord) throws -> MetrologyReport {
        try record.validate()
        let points = record.observations
        let x = points.map(\.phaseNanoseconds)
        let t = points.map(\.elapsedSeconds)
        let count = Double(x.count)
        let mean = x.reduce(0, +) / count
        let meanTime = t.reduce(0, +) / count
        let varianceTime = t.reduce(0) { $0 + pow($1 - meanTime, 2) }
        let covariance = zip(t, x).reduce(0) { $0 + ($1.0 - meanTime) * ($1.1 - mean) }
        let slope = covariance / varianceTime
        let intercept = mean - slope * meanTime
        let absolute = x.map(abs).sorted()
        let spacings = (1..<t.count).map { t[$0] - t[$0 - 1] }
        let summary = PhaseSummary(count: x.count, durationSeconds: t.last! - t[0],
            meanNanoseconds: mean, rmsNanoseconds: rms(x), dynamicRMSNanoseconds: rms(x.map { $0 - mean }),
            p95AbsoluteNanoseconds: absolute[Int(ceil(0.95 * count)) - 1], maximumAbsoluteNanoseconds: absolute.last!,
            peakToPeakNanoseconds: x.max()! - x.min()!, slopeNanosecondsPerSecond: slope,
            interceptNanoseconds: intercept,
            detrendedRMSNanoseconds: rms(zip(t, x).map { $0.1 - (intercept + slope * $0.0) }),
            minimumSpacingSeconds: spacings.min()!, maximumSpacingSeconds: spacings.max()!,
            thermalCorrelation: thermal(points))
        let estimates = record.sampleIntervalSeconds.map { stability(x, interval: $0) } ?? []
        return MetrologyReport(record: record, summary: summary, estimates: estimates)
    }

    private static func rms(_ values: [Double]) -> Double {
        sqrt(values.reduce(0) { $0 + $1 * $1 } / Double(values.count))
    }

    private static func thermal(_ points: [PhaseObservation]) -> ThermalCorrelation? {
        let pairs = points.compactMap { point in point.temperatureCelsius.map { ($0, point.phaseNanoseconds) } }
        guard pairs.count >= 8 else { return nil }
        let temperatures = pairs.map(\.0)
        let span = temperatures.max()! - temperatures.min()!
        guard span >= 0.1 else { return nil }
        let meanT = temperatures.reduce(0, +) / Double(pairs.count)
        let meanX = pairs.map(\.1).reduce(0, +) / Double(pairs.count)
        let tt = pairs.reduce(0) { $0 + pow($1.0 - meanT, 2) }
        let xx = pairs.reduce(0) { $0 + pow($1.1 - meanX, 2) }
        guard tt > 0, xx > 0 else { return nil }
        let tx = pairs.reduce(0) { $0 + ($1.0 - meanT) * ($1.1 - meanX) }
        return ThermalCorrelation(pairedCount: pairs.count, temperatureSpanCelsius: span,
            phaseSlopeNanosecondsPerCelsius: tx / tt, pearsonR: min(1, max(-1, tx / sqrt(tt * xx))))
    }

    /// Independent phase-data implementation of NIST SP 1065. Overlapping term
    /// counts are not independent observations or equivalent degrees of freedom.
    private static func stability(_ x: [Double], interval: Double) -> [StabilityEstimate] {
        var output: [StabilityEstimate] = []
        var m = 1
        let n = x.count
        while n - m >= 3 {
            let tau = Double(m) * interval
            func append(_ metric: StabilityEstimate.Metric, _ value: Double, _ terms: Int) {
                if terms >= 3 {
                    output.append(.init(metric: metric, averagingFactor: m, tauSeconds: tau, value: value,
                        unit: metric.frequency ? "fractional frequency" : "ns", termCount: terms))
                }
            }
            if n - 2 * m >= 3 {
                let differences = (0..<(n - 2 * m)).map { x[$0 + 2 * m] - 2 * x[$0 + m] + x[$0] }
                append(.adev, rms(differences) * 1e-9 / (sqrt(2) * tau), differences.count)
                let terms = n - 3 * m + 1
                if terms >= 3 {
                    var sum = differences.prefix(m).reduce(0, +)
                    var squares = sum * sum
                    if terms > 1 {
                        for j in 1..<terms {
                            sum += differences[j + m - 1] - differences[j - 1]
                            squares += sum * sum
                        }
                    }
                    let modified = sqrt(squares / Double(terms)) * 1e-9 / (sqrt(2) * Double(m) * tau)
                    append(.mdev, modified, terms)
                    append(.tdev, tau * modified * 1e9 / sqrt(3), terms)
                }
            }
            if n - 3 * m >= 3 {
                let third = (0..<(n - 3 * m)).map { x[$0 + 3 * m] - 3 * x[$0 + 2 * m] + 3 * x[$0 + m] - x[$0] }
                append(.hdev, rms(third) * 1e-9 / (sqrt(6) * tau), third.count)
            }
            // Monotone deques keep the m+1 endpoint-inclusive MTIE windows O(N).
            var maxima: [Int] = [], minima: [Int] = []
            var maxHead = 0, minHead = 0, worstRange = 0.0
            for i in x.indices {
                while maxHead < maxima.count && maxima[maxHead] < i - m { maxHead += 1 }
                while minHead < minima.count && minima[minHead] < i - m { minHead += 1 }
                while maxima.count > maxHead && x[maxima.last!] <= x[i] { maxima.removeLast() }
                while minima.count > minHead && x[minima.last!] >= x[i] { minima.removeLast() }
                maxima.append(i); minima.append(i)
                if i >= m { worstRange = max(worstRange, x[maxima[maxHead]] - x[minima[minHead]]) }
            }
            append(.mtie, worstRange, n - m)
            append(.tieRMS, rms((0..<(n - m)).map { x[$0 + m] - x[$0] }), n - m)
            m *= 2
        }
        return output
    }
}
