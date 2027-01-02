// SPDX-License-Identifier: BSD-3-Clause
import Foundation

enum CardViewRequest: String {
    case standard, sky, sensors, mro50, art
    case artSky = "art-sky", artSensors = "art-sensors", artClock = "art-mro50"
}

enum Oscillator: String, CaseIterable {
    case sa53 = "SA53"
    case mro50 = "mRO-50"
}

struct ARTReading: Codable {
    let locked, enabled, serialRoute: Bool?
    let fine, coarse, temperature: UInt32?
    let phaseEnabled: Bool?
    let phaseNS: Double?

    var phase: Double? { phaseEnabled == true ? phaseNS : nil }
    static let demo = ARTReading(locked: true, enabled: true, serialRoute: false,
                                 fine: 2450, coarse: 4186543, temperature: 1749,
                                 phaseEnabled: false, phaseNS: nil)
}

struct AtomicReading: Codable {
    let card: String
    let values: [String: Double]
    let issues: Int

    func checked(for id: String) throws -> Self {
        guard card == id, !values.isEmpty, values.count <= 32, (0...64).contains(issues),
              values.values.allSatisfy({ $0.isFinite && abs($0) <= 1e15 }) else {
            throw StudioIssue("Invalid oscillator response for the selected card.")
        }
        return self
    }

    func snapshot(at date: Date) -> SA53Snapshot {
        let fields = values.mapValues { value in
            value.rounded() == value ? String(Int64(value)) : String(value)
        }
        return SA53Snapshot(capturedAt: date, serviceID: 0, values: fields, warnings: [])
    }

    static let demo = Self(card: "card", values: [
        "Locked": 1, "LockProgress": 100, "PpsInDetected": 1, "Disciplining": 1,
        "DisciplineLocked": 1, "JamSyncing": 0, "PhaseMetering": 1, "Phase": 3.2,
        "Temperature": 58920, "PowerSupply": 5048, "Alarms": 0, "TotalRuntime": 9383767
    ], issues: 0)
}

struct SensorChannel: Identifiable {
    let id, name, unit: String
    private let range: ClosedRange<Double>
    init(_ id: String, _ name: String, _ unit: String, _ range: ClosedRange<Double>) {
        self.id = id; self.name = name; self.unit = unit; self.range = range
    }

    static let temperatures = [
        Self("board1","Sensor 1","°C",-100...200), Self("board2","Sensor 2","°C",-100...200),
        Self("board3","Sensor 3","°C",-100...200), Self("ambient","Ambient","°C",-100...200),
        Self("humidityTemp","Humidity probe","°C",-100...200), Self("pressureTemp","Pressure probe","°C",-100...200)
    ]
    static let air = [Self("humidity","Humidity","% RH",0...100), Self("pressure","Pressure","hPa",1...2000),
                      Self("dew","Dew point","°C",-150...150)]
    static let rails = ["12","5","3.3"].flatMap { rail in
        [Self("v"+rail,rail+" V rail","V",0...60), Self("a"+rail,rail+" V current","A",-100...100),
         Self("w"+rail,rail+" V power","W",-1000...1000)]
    }
    static let all = temperatures + air + rails
    static func valid(_ id: String, _ value: Double) -> Bool {
        all.first { $0.id == id }?.range.contains(value) == true
    }
    static func demo(_ t: Double) -> [String: Double] {
        ["board1": 42.4 + sin(t/8), "board2": 48.1 + 0.4*cos(t/9), "board3": 40.8 + sin(t/12),
         "humidity": 26.4 + cos(t/12), "pressure": 1004.5 + 0.8*sin(t/10), "dew": 13.4 + 0.1*sin(t),
         "v12": 12.04 + 0.01*cos(t/4), "a12": 0.94, "w12": 11.32]
    }
}

struct SkyCapture {
    private(set) var epoch: Int?
    private var epochArrival: Date?
    private(set) var received: Date?
    private(set) var satellites: [Satellite] = []
    private(set) var qualifying = false

    // A previous visit may have left a valid plot. Keep it as history, but
    // requalify the receiver after a pause, reconnect or clock discontinuity.
    mutating func restart() {
        epoch = nil
        epochArrival = nil
        qualifying = true
    }

    mutating func ingest(_ snapshot: Snapshot, now: Date) {
        if snapshot.direct {
            guard let next = snapshot.skyEpoch, (0..<604800000).contains(next),
                  !snapshot.satellites.isEmpty else { return }
            // An idle UART can contain an old but valid frame. Require two
            // advancing epochs at a plausible rate before displaying geometry.
            guard let previous = epoch, let arrival = epochArrival else {
                qualifying = true
                epoch = next
                epochArrival = now
                return
            }
            let elapsed = (next - previous + 604800000) % 604800000
            // Ignore a late frame instead of moving the baseline backwards.
            // After a receiver reset allow a new baseline once the old one expires.
            guard elapsed > 0 else { return }
            let delta = now.timeIntervalSince(arrival)
            if elapsed >= 302400000 && delta < 15 { return }
            epoch = next
            epochArrival = now
            guard delta >= 0, elapsed < 302400000, abs(Double(elapsed) / 1000 - delta) <= 7 else {
                qualifying = true
                return
            }
        }
        qualifying = false
        satellites = snapshot.satellites
        received = now
    }
    func fresh(at now: Date, interval: Int) -> Bool {
        guard !qualifying, let received else { return false }
        return (0...Double(max(10, interval + 4))).contains(now.timeIntervalSince(received))
    }
}

struct EnvironmentSample: Identifiable {
    let id: Date
    let values: [String: Double]
    let received: Date
}

// Never synthesize samples for missing probes. Retain the last real value
// for each channel separately, including its original capture and receipt.
struct SensorHistory {
    private(set) var samples: [EnvironmentSample] = []
    private(set) var latest: [String: EnvironmentSample] = [:]
    var values: [String: Double] {
        latest.reduce(into: [:]) { $0[$1.key] = $1.value.values[$1.key] }
    }

    mutating func ingest(_ values: [String: Double]?, sampled: Double, now: Date) {
        guard let values, !values.isEmpty else { return }
        let sample = EnvironmentSample(id: Date(timeIntervalSince1970: sampled), values: values, received: now)
        if let last = samples.last, sample.id <= last.id { return }
        samples.append(sample)
        if samples.count > 120 { samples.removeFirst(samples.count - 120) }
        for key in values.keys { latest[key] = sample }
    }

    func current(_ key: String, sampled: Double, at now: Date, interval: Int) -> Bool {
        guard let sample = latest[key], sample.id == Date(timeIntervalSince1970: sampled) else { return false }
        return IMUReading.isRecent(received: sample.received, now: now, interval: interval)
    }
}
