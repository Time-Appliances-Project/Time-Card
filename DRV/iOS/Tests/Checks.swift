// SPDX-License-Identifier: BSD-3-Clause
import Foundation
import Network
import simd
@main struct Checks {
    static func checkDiscovery() throws {
        let now = ContinuousClock.now
        var hints = CardHints()
        func notice(_ host: String) -> Data { Data("TimeCardStudio/1 \(host)".utf8) }
        let hint = notice("10.0.0.8")
        let source = IPv4Address("10.0.0.8")!
        for ip in ["127.0.0.1", "172.32.0.1", "192.169.1.2", "169.254.10.8", "224.0.0.1"] {
            hints.receive(hint, from: IPv4Address(ip)!, now: now)
            hints.receive(notice(ip), from: source, now: now)
        }
        hints.receive(notice("10.0.0.8:22"), from: source, now: now)
        hints.receive(notice("10.0.0.8\0"), from: source, now: now)
        hints.receive(Data("TimeCardStudio/1/other".utf8), from: source, now: now)
        precondition(hints.hosts.isEmpty)
        hints.receive(hint, from: source, now: now)
        hints.receive(notice("172.16.0.3"), from: source, now: now)
        hints.receive(notice("192.168.0.2"), from: source, now: now)
        hints.receive(hint, from: source, now: now.advanced(by: .seconds(6)))
        precondition(hints.hosts == ["10.0.0.8", "172.16.0.3", "192.168.0.2"])
        hints.expire(at: now.advanced(by: .seconds(12)))
        precondition(hints.hosts == ["10.0.0.8"])
        hints.expire(at: now.advanced(by: .seconds(18)))
        precondition(hints.hosts.isEmpty)
        let code = "https://10.0.0.8:9462/v1/snapshot#" + String(repeating: "b", count: 64)
            + "." + String(repeating: "x", count: 43)
        let paired = try Pairing(code)
        precondition(paired.matchesDirectHost("10.0.0.8") && !paired.matchesDirectHost("10.0.0.9"))
        let other = try Pairing(code.replacingOccurrences(of: ":9462", with: ":9463"))
        precondition(!other.matchesDirectHost("10.0.0.8"))
        var snapshot = Snapshot.demo(at: 1800000000)
        precondition(!snapshot.direct)
        snapshot.transport = "direct"
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(Snapshot.self, from: data).checked()
        precondition(decoded.direct)
        print("PASS private discovery, deduplication, expiry, pairing match and direct transport")
    }

    static func checkIMU() throws {
        precondition(IMUSource.initial(connected: false, isPhone: true) == .device)
        precondition(IMUSource.initial(connected: false, isPhone: false) == .demo)
        precondition(IMUSource.initial(connected: true, isPhone: true) == .card)
        precondition(IMUSource.initial(connected: true, isPhone: false) == .card)
        let reading = IMUReading.demo(seconds: 1)
        precondition(reading.valid && abs(reading.gravity!.magnitude - 9.80665) < 1e-8)
        let angles = reading.quaternion.eulerDegrees!
        precondition(abs(angles.y - 0.46 * sin(0.38) * 180 / Double.pi) < 1e-6)
        let tilted = MotionQuaternion(x: 0.5, y: 0.5, z: -0.5, w: 0.5)
        let mounted = IMUReading(chip: "BNO08x", quaternion: tilted, wiwi: true)
        let up = SIMD3<Double>(0, 1, 0)
        precondition(simd_distance(mounted.frame.attitude(tilted)!.act(up), up) < 1e-8)
        let now = Date()
        precondition(IMUReading.isRecent(received: now, now: now, interval: 2))
        precondition(!IMUReading.isRecent(received: now, now: now.addingTimeInterval(7), interval: 2))
        precondition(!IMUReading.isRecent(received: nil, now: now, interval: 2))
        let original = Snapshot.demo(at: 1800000000)
        var cards = original.clocks
        cards[0].imu = mounted
        cards[1].imu = IMUReading(chip: "BNO055", quaternion: .init(x: 0, y: 0, z: 0, w: 0))
        cards[2].imu = IMUReading(chip: "BNO055", quaternion: tilted, calibration: 4)
        let data = try JSONEncoder().encode(Snapshot(version: 1, sampled: original.sampled,
                                                    clocks: cards, satellites: [], warnings: []))
        let decoded = try JSONDecoder().decode(Snapshot.self, from: data).checked()
        precondition(decoded.clocks.count == 4 && decoded.clocks[0].imu?.frame == .wiwi)
        precondition(decoded.clocks.dropFirst().allSatisfy { $0.imu == nil })
        let malformed = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"quaternion\"", with: "\"missing\"")
        let partial = try JSONDecoder().decode(Snapshot.self, from: Data(malformed.utf8)).checked()
        precondition(partial.clocks.count == 4 && partial.clocks.allSatisfy { $0.imu == nil })
        print("PASS motion, sensor frames, stale readings, partial and legacy clock snapshots")
    }

    static func checkInstruments() throws {
        let start = Date(timeIntervalSince1970: 1800000000)
        var data = Snapshot.demo(at: start.timeIntervalSince1970)
        data.transport = "direct"
        var sky = SkyCapture()
        func report(_ epoch: Int, _ seconds: Double) {
            data.skyEpoch = epoch
            sky.ingest(data, now: start.addingTimeInterval(seconds))
        }
        report(604408000, 0)
        report(604798000, 2)
        precondition(sky.received == nil && sky.satellites.isEmpty)
        report(0, 4)
        precondition(sky.satellites.count == 23 && sky.fresh(at: start.addingTimeInterval(5), interval: 2))
        report(0, 10)
        report(604798000, 12)
        precondition(!sky.fresh(at: start.addingTimeInterval(15), interval: 2))
        report(14000, 16)
        precondition(sky.fresh(at: start.addingTimeInterval(16), interval: 2))
        sky.restart()
        precondition(sky.satellites.count == 23 && !sky.fresh(at: start.addingTimeInterval(16), interval: 2))
        report(20000, 17)
        report(4255000, 18)
        precondition(!sky.fresh(at: start.addingTimeInterval(19), interval: 2))
        report(4257000, 20)
        precondition(sky.fresh(at: start.addingTimeInterval(20), interval: 2))

        var sensors = SensorHistory()
        sensors.ingest(["board1": 42, "humidity": 0], sampled: 2, now: start)
        sensors.ingest(nil, sampled: 3, now: start.addingTimeInterval(1))
        sensors.ingest([:], sampled: 4, now: start.addingTimeInterval(2))
        precondition(sensors.samples.count == 1 && sensors.values["board1"] == 42)
        precondition(!sensors.current("board1", sampled: 4, at: start.addingTimeInterval(2), interval: 2))
        let next = start.addingTimeInterval(3)
        sensors.ingest(["board1": 43], sampled: 5, now: next)
        precondition(sensors.current("board1", sampled: 5, at: next, interval: 2))
        precondition(!sensors.current("board1", sampled: 5, at: next.addingTimeInterval(8), interval: 2))
        precondition(sensors.values["humidity"] == 0 && !sensors.current("humidity", sampled: 5, at: next, interval: 2))
        precondition(sensors.samples.count == 2 && sensors.latest["humidity"]?.received == start)

        var card = data.clocks[0]
        card.profile = 4
        card.id = "pci-8"
        var dual = Snapshot(version: 1, sampled: data.sampled, clocks: [card], satellites: [], warnings: [],
                            transport: "direct", telemetry: true, sa53Enabled: true, artCard: "pci-9", mro50: .demo)
        let dualData = try JSONEncoder().encode(dual)
        let decodedPair = try JSONDecoder().decode(Snapshot.self, from: dualData).checked()
        let legacy = CardSource.inventory(decodedPair)
        precondition(legacy.map(\.oscillator) == [.sa53, .mro50] && legacy[1].role == .oscillatorOnly)
        precondition(legacy[1].request(.mro50) == .mro50 && legacy[1].request(.sky) == .standard)
        precondition(decodedPair.mro50?.fine == 2450)
        dual.artInstruments = true
        let sources = CardSource.inventory(dual)
        let secondary = sources[1]
        precondition(secondary.id == "pci-9" && secondary.role == .secondary && secondary.oscillator == .mro50)
        precondition(sources[0].oscillator == .sa53 && sources[0].request(.sky) == .sky)
        precondition(secondary.request(.sky) == .artSky && secondary.request(.standard) == .art)
        precondition(secondary.request(.sensors) == .artSensors && secondary.request(.mro50) == .artClock)
        precondition(!secondary.matches(dual) && !secondary.matches(decodedPair))
        var art = card
        art.profile = 2
        art.id = secondary.id
        let other = Snapshot(version: 1, sampled: data.sampled, clocks: [art], satellites: [], warnings: [],
                             transport: "direct", telemetry: true, artCard: art.id, artInstruments: true)
        precondition(secondary.matches(other) && !sources[0].matches(other))
        precondition(CardSource.inventory(other).count == 1 && CardSource.inventory(other)[0].oscillator == .mro50)
        dual.artCard = "pci-8"
        precondition(!dual.artAvailable && CardSource.inventory(dual).map(\.oscillator) == [.sa53])
        dual.transport = nil
        precondition(CardSource.inventory(dual).first?.oscillator == nil)
        print("PASS GNSS reacquisition, last-valid sensor history, ART and dual-clock selection")
        card.sensors = ["humidity": 101, "v12": 12.1, "board1": 0, "bogus": 1]
        let packet = Snapshot(version: 1, sampled: data.sampled, clocks: [card], satellites: [], warnings: [])
        let bytes = try JSONEncoder().encode(packet)
        let decoded = try JSONDecoder().decode(Snapshot.self, from: bytes).checked()
        precondition(decoded.clocks[0].sensors == ["v12": 12.1, "board1": 0])
        let broken = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "12.1", with: "\"invalid\"")
        let partial = try JSONDecoder().decode(Snapshot.self, from: Data(broken.utf8)).checked()
        precondition(partial.clocks[0].sensors == nil)
        let reading = try AtomicReading.demo.checked(for: "card")
        precondition((try? reading.checked(for: "other")) == nil)
        precondition(reading.snapshot(at: start).phaseMeasurement == 3.2)
        for change in [["PpsInDetected": 0.0], ["JamSyncing": 1], ["Disciplining": 0, "PhaseMetering": 0]] {
            let fields = reading.values.merging(change) { _, replacement in replacement }
            let held = AtomicReading(card: "card", values: fields, issues: 0)
            precondition(held.snapshot(at: start).phaseMeasurement == nil)
        }
        print("PASS satellite freshness and rollover, sensor validity, card identity and phase qualification")
    }

    static func main() throws {
        try checkInstruments()
        try checkDiscovery()
        try checkIMU()
        let sample = try Snapshot.demo(at:1800000000).checked()
        precondition(sample.clocks.count == 4 && sample.satellites.count == 23)
        let linear=(0..<64).map { Point(time:Double($0),ns:Double($0)*10+4) }
        let stats=Statistics(linear)
        precondition(stats.median == 319 && abs(stats.slope-10)<1e-9)
        for row in Stability.measure(linear) {
            precondition(row.adev == 0 && row.mtie == Double(row.id)*10)
        }
        let phase = (0..<35).map { Point(time:Double($0),ns:cos(Double($0))*1000) }
        for row in Stability.measure(phase) {
            var worst=0.0
            for i in 0..<(phase.count-row.id) {
                let values=phase[i...i+row.id].map(\.ns)
                worst=max(worst,values.max()!-values.min()!)
            }
            precondition(abs(worst-row.mtie)<1e-9)
        }
        precondition(Stability.measure(Array(linear.prefix(4))).isEmpty)
        for kind in Controller.allCases {
            let simulated=kind.simulate(drift:28,noise:0,gain:0.3,initial:-830)
            precondition(abs(simulated.last!.ns)<0.1)
        }
        for invalid in ["time_s,te_ns\n0,1\n1,nan","x,y\n0,1\n1,2","time_s,te_ns\n1,1\n0,1"] {
            precondition((try? Recording.parse(invalid)) == nil)
        }
        let csv=Recording(id:UUID(),name:"test",created:Date(),points:linear).csv
        let decoded=try Recording.parse(csv)
        precondition(decoded.map(\.ns)==linear.map(\.ns))
        let sampleCode="https://127.0.0.1:9462/v1/snapshot#"+String(repeating:"0",count:64)+"."+String(repeating:"s",count:43)
        let pairing=try Pairing(sampleCode)
        precondition(pairing.address.fragment == nil && pairing.address.user == nil)
        precondition((try? Pairing(sampleCode.replacingOccurrences(of:"https",with:"http"))) == nil)
        precondition((try? Pairing(sampleCode.replacingOccurrences(of:"127.",with:"user@127."))) == nil)
        precondition((try? PacketReader.read(Data(repeating:0,count:128))) == nil)
        print("PASS telemetry validation, statistics, MTIE, ADEV, PI, linear fit, Kalman, CSV and pairing")
        if CommandLine.arguments.count>1 {
            let root=URL(fileURLWithPath:CommandLine.arguments[1])
            let packets=try Data(contentsOf:root.appendingPathComponent("loop.pcap"))
            let (p,series)=try PacketReader.read(packets)
            print("Domain \(p.domain), Sync \(p.sync), paired \(p.paired), missing \(p.missing), requests \(p.requests), responses \(p.responses), period \(p.period) ns")
            precondition(p.domain==73 && p.sync==1552 && p.paired==1552 && p.missing==0)
            precondition(p.requests==396 && p.responses==378 && series.count==1551)
            let phase=try Recording.parse(String(contentsOf:root.appendingPathComponent("phase.csv"),encoding:.utf8))
            let report=Statistics(phase)
            print("Saleae \(phase.count) pairs, median \(report.median) ns, absolute P95 \(report.p95) ns")
            precondition(phase.count==78 && abs(report.p95-80523.94)<0.01)
            precondition((try? PacketReader.read(packets.dropLast())) == nil)
        }
    }
}
