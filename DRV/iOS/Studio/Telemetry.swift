// SPDX-License-Identifier: BSD-3-Clause
import Foundation

struct Satellite: Codable, Identifiable {
    let id: String
    let el, az, snr: Int
    var used: Bool?
}
struct Route: Codable, Identifiable {
    let id, direction, function: String
}
struct Frequency: Codable, Identifiable {
    let id: String
    let hz: Double?
    let state: String
}

// Keep decoding strict for timing data, but let older or malformed optional
// sensor reports drop out without rejecting the entire clock snapshot.
private extension KeyedDecodingContainer {
    func decodeIfPresent(_ type: [String: Double].Type, forKey key: Key) -> [String: Double]? {
        guard let values = try? decode(type, forKey: key), values.count <= 32 else { return nil }
        return values.filter { SensorChannel.valid($0.key, $0.value) }
    }

    func decodeIfPresent(_ type: IMUReading.Type, forKey key: Key) -> IMUReading? {
        guard let sample = try? decode(type, forKey: key), sample.valid else { return nil }
        return sample
    }
}

struct DeviceClock: Codable, Identifiable {
    var id, name, source: String
    var phase, width, epoch: Int64
    var epochPlausible: Bool { epoch >= 946684800000000000 }
    var locked: Bool?
    var fix: String?
    var visible, used: Int?
    var driver: String?
    var inputs, outputs: Int?
    var pins: [String] = []
    var routes: [Route] = []
    var frequencies: [Frequency] = []
    var imu: IMUReading?
    var reference: String?
    var sensors: [String: Double]?
    var profile: Int?
}
struct Snapshot: Codable {
    let version: Int
    let sampled: Double
    let clocks: [DeviceClock]
    let satellites: [Satellite]
    let warnings: [String]
    var transport: String? = nil
    var telemetry: Bool?
    var sa53Enabled: Bool?
    var skyEpoch: Int?
    var artCard: String?
    var mro50: ARTReading?
    var artInstruments: Bool?
    var direct: Bool { transport == "direct" }

    var artAvailable: Bool {
        guard direct, let artCard, let primary = clocks.first else { return false }
        return artCard.hasPrefix("pci-") && (5...24).contains(artCard.count) &&
            UInt64(artCard.dropFirst(4)) != nil && (primary.profile == 2) == (primary.id == artCard)
    }

    func checked() throws -> Self {
        guard version == 1, sampled.isFinite, sampled > 0, clocks.count <= 64, satellites.count <= 128,
              Set(clocks.map(\.id)).count == clocks.count,
              Set(satellites.map(\.id)).count == satellites.count,
              clocks.allSatisfy({ !$0.id.isEmpty && $0.name.count < 256 && $0.width >= 0 &&
                  $0.epoch > 0 && $0.routes.count <= 32 && $0.frequencies.count <= 32 }),
              satellites.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 12 && (0...90).contains($0.el) && (0..<360).contains($0.az) && (0...99).contains($0.snr) })
        else { throw StudioIssue("Invalid timing data. Check the gateway version.") }
        return self
    }

    static func demo(at time: Double) -> Self {
        let tick = Int64(time * 1e9)
        let satellites = (0..<23).map { i in
            Satellite(id: ["GP","GA","GL","GB"][i%4] + String(format:"%02d",i+1),
                      el: Int(12 + Double(i*37%70)), az: (i*137+Int(time/45))%360,
                      snr: i%6 == 0 ? 0 : 27 + i*17%22, used: i%6 != 0 && i < 20)
        }
        let first = DeviceClock(id:"card", name:"WiWi Time Card", source:"GNSS receiver", phase:Int64(16*sin(time/4)),
                                width:930, epoch:tick, locked:true, fix:"3-D fix", visible:23, used:16,
                                driver:"1.52", inputs:4, outputs:4, pins:[],
                                routes:[Route(id:"1",direction:"output",function:"PPS"),
                                        Route(id:"2",direction:"input",function:"10 MHz")],
                                frequencies:[Frequency(id:"1",hz:10000000.003,state:"measuring")],
                                reference:"External PPS", sensors: SensorChannel.demo(time), profile:4)
        var clocks = [first]
        for i in 1...3 {
            let x = time + Double(i) * 3.1
            let phase = 49*sin(x/6) + 15*cos(x*1.4) + 7*sin(x*2.8)
            clocks.append(DeviceClock(id:"ptp\(i)",name:["Port 1","Port 2","Orolia/Safran ART"][i-1],
                       source:i == 3 ? "ART PHC" : "Ethernet PHC",
                       phase:Int64(phase * Double(i) + Double(i*42)), width:Int64(i*215),
                       epoch:tick,locked:i == 2 ? nil : true,inputs:2,outputs:2,profile:i == 3 ? 2 : nil))
        }
        return Snapshot(version:1,sampled:time,clocks:clocks,satellites:satellites,warnings:[])
    }
}

// Keep identity separate from measurements. Only the selected service is
// sampled, and switching back must never replay a prior card's instruments.
struct CardSource: Identifiable, Equatable {
    enum Role { case primary, secondary, oscillatorOnly, gateway, demo }
    let id: String
    let name: String
    let role: Role
    let oscillator: Oscillator?

    static func inventory(_ snapshot: Snapshot, demo: Bool = false) -> [Self] {
        var result = snapshot.clocks.map { card in
            let sa53 = [1,3,4].contains(card.profile ?? 0) ||
                (card.profile == nil && snapshot.sa53Enabled == true)
            let clock: Oscillator? = card.profile == 2 ? .mro50 : sa53 ? .sa53 : nil
            return Self(id: card.id, name: card.name,
                role: demo ? .demo : snapshot.direct ? .primary : .gateway,
                oscillator: snapshot.direct || demo ? clock : nil)
        }
        if snapshot.artAvailable, let id = snapshot.artCard, !result.contains(where: { $0.id == id }) {
            result.append(Self(id: id, name: "Orolia/Safran ART",
                role: snapshot.artInstruments == true ? .secondary : .oscillatorOnly, oscillator: .mro50))
        }
        return result
    }

    func request(_ view: CardViewRequest) -> CardViewRequest {
        if role == .oscillatorOnly { return view == .mro50 ? .mro50 : .standard }
        guard role == .secondary else { return view }
        switch view {
        case .sky: return .artSky
        case .sensors: return .artSensors
        case .mro50: return .artClock
        default: return .art
        }
    }

    func matches(_ data: Snapshot) -> Bool {
        switch role {
        case .primary: return data.direct && data.clocks.count == 1 && data.clocks.first?.id == id
        case .secondary:
            return data.artInstruments == true && data.artAvailable && data.artCard == id &&
                data.clocks.count == 1 && data.clocks.first?.id == id && data.clocks.first?.profile == 2
        case .oscillatorOnly: return data.artAvailable && data.artCard == id && data.clocks.first?.id != id
        case .gateway, .demo: return !data.direct
        }
    }
}

struct StudioIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Point: Codable, Identifiable {
    let time, ns: Double
    var id: Double { time }
}
struct Statistics {
    let mean, median, deviation, peak, p95, span, slope: Double
    init(_ points: [Point]) {
        let n = Double(max(points.count,1))
        let values = points.map(\.ns)
        let avg = values.reduce(0,+)/n
        mean = avg
        func percentile(_ input: [Double], _ q: Double) -> Double {
            let sorted = input.sorted()
            if sorted.isEmpty { return 0 }
            let x = Double(sorted.count - 1)*q
            let a = Int(x), b = min(a+1,sorted.count-1)
            return sorted[a]+(sorted[b]-sorted[a])*(x-Double(a))
        }
        median = percentile(values,0.5)
        p95 = percentile(values.map(abs),0.95)
        deviation = sqrt(values.reduce(0) { $0 + pow($1-avg,2) }/n)
        peak = values.map(abs).max() ?? 0
        span = (values.max() ?? 0) - (values.min() ?? 0)
        let center = points.map(\.time).reduce(0,+)/n
        let xx = points.reduce(0) { $0 + pow($1.time-center,2) }
        slope = xx > 0 ? points.reduce(0) { $0 + ($1.time-center)*($1.ns-avg) }/xx : 0
    }
}

struct Recording: Identifiable, Codable {
    let id: UUID
    let name: String
    let created: Date
    let points: [Point]
    var packetSummary: PacketSummary?
    var csv: String {
        let start = points.first?.time ?? 0
        return "time_s,te_ns\n" + points.map { "\($0.time-start),\($0.ns)" }.joined(separator:"\n") + "\n"
    }
    static func parse(_ csv: String) throws -> [Point] {
        let rows = csv.split(whereSeparator: \.isNewline)
        guard (3...10001).contains(rows.count), rows[0].trimmingCharacters(in:.whitespaces) == "time_s,te_ns"
        else { throw StudioIssue("Use a time_s,te_ns CSV with 2 to 10,000 samples.") }
        var samples:[Point] = []
        for row in rows.dropFirst() {
            let fields = row.split(separator:",",omittingEmptySubsequences:false)
            guard fields.count == 2,let t=Double(fields[0]),let y=Double(fields[1]),
                  t.isFinite, y.isFinite, abs(t)<1e12, abs(y)<1e18, t > (samples.last?.time ?? -.infinity)
            else { throw StudioIssue("Times must increase and all samples must be finite numbers.") }
            samples.append(Point(time:t,ns:y))
        }
        return samples
    }
}

enum Controller: String, CaseIterable, Identifiable {
    case pi = "PI", linear = "Linear fit", kalman = "Kalman"
    var id: String { rawValue }
    func simulate(drift: Double, noise: Double, gain: Double, initial: Double) -> [Point] {
        var phase = initial, integral = 0.0, correction = 0.0
        var observed:[Point] = []
        var estimate = initial, velocity = 0.0
        var p00 = 1e6, p01 = 0.0, p11 = 1e4
        var result:[Point] = []
        var accumulated = 0.0
        for k in 0..<151 {
            let t=Double(k)
            result.append(Point(time:t, ns:phase))
            let measured = phase + noise * (sin(t*1.81)+cos(t*0.33)+sin(t*2.41))/1.5
            switch self {
            case .pi:
                integral = max(-500,min(500,integral+measured*gain*gain*0.2))
                correction = measured*gain+integral
            case .linear:
                observed.append(Point(time:t, ns:measured+accumulated))
                let window = Array(observed.suffix(12))
                let fit = Statistics(window)
                let prediction = fit.mean + fit.slope * (t-window[0].time)/2
                correction = fit.slope + (prediction-accumulated)*gain
            case .kalman:
                let a = p00+2*p01+p11+1, b = p01+p11, c = p11+0.05
                let innovation = measured-(estimate+velocity-correction)
                let residual = a+max(1,noise*noise)
                estimate = estimate+velocity-correction+a/residual*innovation
                velocity += b/residual*innovation
                p00 = a-a*a/residual
                p01 = b-a*b/residual
                p11 = c-b*b/residual
                correction = velocity+gain*estimate
            }
            correction = min(500,max(-500,correction))
            phase += drift-correction
            accumulated += correction
        }
        return result
    }
}
