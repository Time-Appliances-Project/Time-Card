/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

struct DynamicsPoint: Codable, Identifiable, Sendable {
    var id: Double { time }
    let time: Double
    let phase: Double // nanoseconds, relative to the declared reference
}
struct DynamicsXY: Codable, Identifiable, Sendable {
    var id: Double { x }
    let x: Double
    let y: Double
}
struct DelayState: Codable, Identifiable, Sendable {
    let id: Int
    let x: Double
    let y: Double
    let z: Double
}
struct NeighborEstimate: Codable, Identifiable, Sendable {
    var id: Int { dimension }
    let dimension: Int
    let fraction: Double?
    let pairs: Int
}
struct HiguchiEstimate: Codable, Sendable {
    let dimension: Double
    let rSquared: Double
    let maximumInterval: Int
    let curve: [DynamicsXY]
}
struct RecurrenceEstimate: Codable, Sendable {
    let matrix: [String]
    let thresholdSigma: Double
    let theilerSamples: Int
    let eligiblePairs: Int
    let recurrentPairs: Int
    let rate: Double?
    let determinism: Double?
    let longestDiagonal: Int
}
struct DynamicsReport: Encodable, Sendable {
    let points: [DynamicsPoint]
    var reason = ""
    var summaryAvailable = false
    var medianInterval = 0.0
    var maximumCadenceDeviation = 0.0
    var dynamicRMS = 0.0
    var drift = 0.0 // phase ns / elapsed second, descriptive only
    var stationarityWarning = ""
    var delay = 0
    var delayMethod = ""
    var ami: [DynamicsXY] = []
    var neighbors: [NeighborEstimate] = []
    var sufficientDimension: Int?
    var states: [DelayState] = []
    var recurrence: RecurrenceEstimate?
    var higuchi: HiguchiEstimate?
    var available: Bool { reason.isEmpty && !states.isEmpty }
    let method = "Finite-record exploratory analysis, newest 384 contiguous samples; <=5% cadence deviation. Raw observations, no detrending, filtering or interpolation. Histogram AMI delay, autocorrelation fallback, FNN ratios 10/2, Theiler max(2,2*delay). Three-coordinate display; fixed-radius recurrence 0.5 sigma, diagonal length >=2, temporal neighbors excluded. Higuchi graph roughness, not attractor dimension. No chaos, causality, stability, UTC, or controller-tuning claim."
}

enum NonlinearDynamics {
    static func median(_ x: [Double]) -> Double {
        let s = x.sorted(); guard !s.isEmpty else { return 0 }
        return s.count.isMultiple(of: 2) ? (s[s.count / 2 - 1] + s[s.count / 2]) / 2 : s[s.count / 2]
    }
    static func fit(_ x: [Double], _ y: [Double]) -> (slope: Double, r2: Double)? {
        guard x.count == y.count, x.count >= 2 else { return nil }
        let mx = x.reduce(0,+) / Double(x.count), my = y.reduce(0,+) / Double(y.count)
        let xx = x.reduce(0) { $0 + pow($1 - mx, 2) }, yy = y.reduce(0) { $0 + pow($1 - my, 2) }
        guard xx > 0 else { return nil }
        let xy = zip(x,y).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
        return (xy / xx, yy > 0 ? min(1, max(0, xy * xy / (xx * yy))) : 1)
    }
    static func analyze(_ input: [DynamicsPoint]) -> DynamicsReport {
        let points = Array(input.suffix(384))
        var result = DynamicsReport(points: points)
        guard !points.isEmpty, points.allSatisfy({ $0.time.isFinite && $0.phase.isFinite && abs($0.phase) <= 1e12 && abs($0.time) <= 1e9 }),
              zip(points, points.dropFirst()).allSatisfy({ $0.time < $1.time }) else {
            result.reason = "Missing, nonfinite, out-of-range or unordered samples. No samples were silently removed."; return result
        }
        guard points.count >= 2 else { result.reason = "Collecting samples: \(points.count)/64."; return result }
        let x = points.map(\.phase), t = points.map(\.time), n = x.count
        let intervals = zip(t.dropFirst(),t).map(-)
        let dt = median(intervals)
        result.medianInterval = dt
        result.maximumCadenceDeviation = intervals.map { abs($0 / dt - 1) }.max() ?? 0
        let mean = x.reduce(0,+) / Double(n)
        let sigma = sqrt(x.reduce(0) { $0 + pow($1 - mean, 2) } / Double(n))
        result.dynamicRMS = sigma
        result.drift = fit(t, x)?.slope ?? 0
        result.summaryAvailable = true
        guard n >= 64 else { result.reason = "Collecting samples: \(n)/64. No synthetic data is substituted."; return result }
        guard dt >= 1e-6, result.maximumCadenceDeviation <= 0.05 else {
            result.reason = "Cadence gate: irregular or gapped samples exceed 5% of the median interval. No resampling is performed."; return result
        }
        guard sigma > 1e-6 else { result.reason = "Signal variation is too small for normalized reconstruction."; return result }
        let z = x.map { ($0 - mean) / sigma }
        let first = Array(z.prefix(n / 2)), second = Array(z.suffix(n / 2))
        func moments(_ v: [Double]) -> (Double, Double) {
            let m = v.reduce(0,+) / Double(v.count)
            return (m, v.reduce(0) { $0 + pow($1 - m, 2) } / Double(v.count))
        }
        let a = moments(first), b = moments(second)
        if abs(a.0 - b.0) > 0.8 || min(a.1,b.1) < 1e-8 || max(a.1,b.1) / max(1e-8,min(a.1,b.1)) > 4 {
            result.stationarityWarning = "Window is nonstationary by split-half mean/variance screening. Drift or a state transition can produce apparent geometry."
        }
        let maxLag = min(32, n / 12)
        result.ami = mutualInformation(z, maximumLag: maxLag)
        if result.ami.count >= 3, let localMinimum = (1..<(result.ami.count - 1)).first(where: {
            result.ami[$0].y <= result.ami[$0 - 1].y && result.ami[$0].y < result.ami[$0 + 1].y
        }) {
            result.delay = Int(result.ami[localMinimum].x); result.delayMethod = "AMI first local minimum"
        } else {
            let correlations = (1...maxLag).map { lag in
                zip(z.dropLast(lag), z.dropFirst(lag)).reduce(0) { $0 + $1.0 * $1.1 } / Double(n - lag)
            }
            if let crossing = correlations.firstIndex(where: { $0 <= exp(-1) }) {
                result.delay = crossing + 1; result.delayMethod = "Autocorrelation 1/e crossing"
            } else {
                result.delay = (correlations.indices.min { abs(correlations[$0]) < abs(correlations[$1]) } ?? 0) + 1
                result.delayMethod = "Minimum |autocorrelation| fallback, no crossing"
            }
        }
        let lag = result.delay
        result.neighbors = falseNeighbors(z, lag: lag)
        result.sufficientDimension = result.neighbors.first { $0.dimension >= 2 && $0.pairs >= 24 && ($0.fraction ?? 1) < 0.05 }?.dimension
        result.states = (2 * lag..<n).map { .init(id: $0, x: z[$0], y: z[$0 - lag], z: z[$0 - 2 * lag]) }
        result.recurrence = recurrence(Array(result.states.suffix(128)), theiler: max(2, 2 * lag))
        result.higuchi = higuchi(z)
        return result
    }
    static func mutualInformation(_ x: [Double], maximumLag: Int) -> [DynamicsXY] {
        guard x.count >= 16, maximumLag >= 1, let lo = x.min(), let hi = x.max(), hi > lo else { return [] }
        let bins = max(8, min(24, Int(sqrt(Double(x.count) / 2).rounded())))
        let labels = x.map { min(bins - 1, max(0, Int(($0 - lo) / (hi - lo) * Double(bins)))) }
        return (1...min(maximumLag, x.count - 8)).map { lag in
            var left = [Int](repeating: 0, count: bins), right = left, joint = [Int](repeating: 0, count: bins * bins)
            for i in lag..<x.count { let a = labels[i - lag], b = labels[i]; left[a] += 1; right[b] += 1; joint[a * bins + b] += 1 }
            let count = Double(x.count - lag)
            var information = 0.0
            for a in 0..<bins { for b in 0..<bins where joint[a * bins + b] > 0 {
                let p = Double(joint[a * bins + b]) / count
                information += p * log(p / (Double(left[a]) * Double(right[b]) / (count * count)))
            } }
            return .init(x: Double(lag), y: max(0, information))
        }
    }
    static func falseNeighbors(_ x: [Double], lag: Int) -> [NeighborEstimate] {
        guard lag > 0 else { return [] }
        return (1...5).compactMap { dimension in
            let start = dimension * lag
            guard x.count - start >= 24 else { return nil }
            var pairs = 0, falseCount = 0
            for i in start..<x.count {
                var best = Double.infinity, nearest: Int?
                for j in start..<x.count where abs(i - j) > max(2, 2 * lag) {
                    let d = (0..<dimension).reduce(0.0) { $0 + pow(x[i - $1 * lag] - x[j - $1 * lag], 2) }
                    if d < best { best = d; nearest = j }
                }
                guard let j = nearest else { continue }
                let extra = abs(x[i - dimension * lag] - x[j - dimension * lag])
                // Exact duplicate states are only false if the next coordinate differs.
                let ratioFalse = best <= 1e-24 ? extra > 1e-12 : extra / sqrt(best) > 10
                pairs += 1
                if ratioFalse || sqrt(best + extra * extra) > 2 { falseCount += 1 }
            }
            return .init(dimension: dimension, fraction: pairs > 0 ? Double(falseCount) / Double(pairs) : nil, pairs: pairs)
        }
    }
    static func recurrence(_ states: [DelayState], theiler: Int) -> RecurrenceEstimate {
        let n = states.count, threshold = 0.5
        var matrix = [[UInt8]](repeating: [UInt8](repeating: 0, count: n), count: n)
        var eligible = 0, recurrent = 0, diagonalPoints = 0, longest = 0
        for i in 0..<n { for j in 0..<n where abs(states[i].id - states[j].id) > theiler {
            eligible += 1
            let a = states[i], b = states[j]
            if pow(a.x - b.x, 2) + pow(a.y - b.y, 2) + pow(a.z - b.z, 2) <= threshold * threshold {
                matrix[i][j] = 1; recurrent += 1
            }
        } }
        if n > 0 { for offset in (1 - n)..<n {
            var run = 0
            func flush() { if run >= 2 { diagonalPoints += run; longest = max(longest, run) }; run = 0 }
            for i in 0..<n {
                let j = i + offset
                if (0..<n).contains(j) && matrix[i][j] == 1 { run += 1 } else { flush() }
            }
            flush()
        } }
        return .init(matrix: matrix.map { String($0.map { $0 == 1 ? "1" : "0" }) }, thresholdSigma: threshold,
                     theilerSamples: theiler, eligiblePairs: eligible, recurrentPairs: recurrent,
                     rate: eligible > 0 ? Double(recurrent) / Double(eligible) : nil,
                     determinism: recurrent > 0 ? Double(diagonalPoints) / Double(recurrent) : nil, longestDiagonal: longest)
    }
    static func higuchi(_ x: [Double]) -> HiguchiEstimate? {
        guard x.count >= 32 else { return nil }
        let maximum = min(32, x.count / 4), n = x.count
        var curve: [DynamicsXY] = []
        for k in 1...maximum {
            var lengths: [Double] = []
            for start in 0..<k {
                let steps = (n - 1 - start) / k
                guard steps >= 2 else { continue }
                let path = (1...steps).reduce(0.0) { $0 + abs(x[start + $1 * k] - x[start + ($1 - 1) * k]) }
                let length = path * Double(n - 1) / Double(steps * k * k)
                // A periodic record can have exactly zero length at a resonant k.
                // Floating-point residue there is not a logarithmic fit point.
                if length > 1e-10 { lengths.append(length) }
            }
            if !lengths.isEmpty { curve.append(.init(x: log(1 / Double(k)), y: log(lengths.reduce(0,+) / Double(lengths.count)))) }
        }
        guard curve.count >= 4, let fit = fit(curve.map(\.x), curve.map(\.y)) else { return nil }
        return .init(dimension: fit.slope, rSquared: fit.r2, maximumInterval: maximum, curve: curve)
    }
}
