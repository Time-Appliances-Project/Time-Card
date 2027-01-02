// SPDX-License-Identifier: BSD-3-Clause
import SwiftUI
import Observation

@MainActor @Observable
final class Monitor {
    var snapshot = Snapshot.demo(at:Date().timeIntervalSince1970)
    private(set) var sources: [CardSource] = []
    var source: CardSource? { sources.first { $0.id == selection } }
    var oscillator: Oscillator? { source?.oscillator }
    var clockOnly: Bool { source?.role == .oscillatorOnly }
    var artStatus: ARTReading? {
        guard oscillator == .mro50, snapshot.artCard == selection,
              source?.matches(snapshot) == true else { return nil }
        return snapshot.mro50
    }
    var selection = "card" {
        didSet {
            guard selection != oldValue else { return }
            clearInstruments()
            if connected && snapshot.direct && !oldValue.isEmpty {
                snapshot = Snapshot(version:1, sampled:0, clocks:[], satellites:[], warnings:[],
                    transport:"direct", telemetry:snapshot.telemetry)
                status = "Connecting"
                warning = nil
                receipt = nil
            }
        }
    }
    var sky = SkyCapture()
    private var skyRetry = false
    func retrySky() {
        sky.restart()
        skyRetry = true
    }
    var sensors = SensorHistory()
    var atomic: AtomicReading?
    var atomicDate: Date?
    var atomicProblem: String?
    var readingAtomic = false
    private var atomicRequested = false
    private var instrumentGeneration = 0
    func requestAtomic() {
        guard !paused, !readingAtomic, connected, snapshot.direct, snapshot.sa53Enabled == true,
              status == "Live", oscillator == .sa53, device != nil else { return }
        atomicProblem = nil
        atomicRequested = true
        readingAtomic = true
    }
    func cancelAtomic() {
        instrumentGeneration += 1
        atomicRequested = false
        readingAtomic = false
    }
    private func clearInstruments() {
        cancelAtomic()
        atomic = nil
        atomicDate = nil
        atomicProblem = nil
        sensors = SensorHistory()
        skyRetry = false
        sky = SkyCapture()
    }
    var history: [String:[Point]] = [:]
    var alarms:[String] = []
    var recordings:[Recording] = []
    var paused = false
    var revision = 0
    var address: String?
    var status = "Demo"
    var warning: String?
    var issue: String?
    var receipt: Date?
    var interval = 2
    var threshold = 200.0
    var offsets:[String:Int] = [:]
    var connected: Bool { address != nil }
    var device: DeviceClock? { snapshot.clocks.first { $0.id == selection } }
    var points:[Point] { history[selection] ?? [] }
    var bias: Int { offsets[selection] ?? 0 }
    private var session:PinnedSession?
    private var capturesURL:URL { URL.documentsDirectory.appendingPathComponent("Recordings.json") }
    private var tripped = Set<String>()
    private var priorLocks:[String:Bool] = [:]
    private var sequence = 0

    init() {
        if FileManager.default.fileExists(atPath:capturesURL.path) {
            do { recordings = try JSONDecoder().decode([Recording].self,from:Data(contentsOf:capturesURL)) }
            catch { issue = "Could not load recordings." }
        }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-lab") {
            let file = URL.documentsDirectory.appendingPathComponent("simulator-pairing.txt")
            if let text = try? String(contentsOf:file,encoding:.utf8), let pairing = try? Pairing(text) {
                try? FileManager.default.removeItem(at:file)
                connect(pairing)
                return
            }
        }
        #endif
        if let code=Pairing.saved(), let pairing=try? Pairing(code) { connect(pairing) }
        else { seed() }
    }

    private func seed() {
        let now = Date().timeIntervalSince1970
        for i in (1...100).reversed() { accept(.demo(at:now-Double(i)),alerts:false) }
        status = "Demo"
    }

    private func reset() {
        clearInstruments()
        sources = []
        revision += 1
        history.removeAll()
        alarms.removeAll()
        offsets.removeAll()
        priorLocks.removeAll()
        tripped.removeAll()
        receipt = nil
        paused = false
        warning = nil
        snapshot = Snapshot(version:1,sampled:0,clocks:[],satellites:[],warnings:[])
    }

    func connect(_ pairing: Pairing) {
        reset()
        session = PinnedSession(pairing)
        address = pairing.address.host
        selection = ""
        status = "Connecting"
    }

    func demo() {
        reset()
        session = nil
        address = nil
        selection = "card"
        seed()
    }

    func setBias(_ value:Int) {
        offsets[selection] = value
        history[selection] = []
        tripped.remove(selection)
    }
    func reading(_ clock:DeviceClock) -> String {
        clock.epochPlausible ? duration(corrected(clock)) : "Epoch unset"
    }
    func corrected(_ clock:DeviceClock) -> Double {
        Double(clock.phase) - Double(offsets[clock.id] ?? 0)*1e9
    }

    private func accept(_ data:Snapshot,alerts:Bool=true) {
        if data.sampled == snapshot.sampled { return }
        if connected && data.sampled < snapshot.sampled {
            clearInstruments()
            history.removeAll()
            alarms.insert("Gateway clock changed. History restarted.", at:0)
        }
        if source?.role != .secondary {
            sources = CardSource.inventory(data, demo: !connected)
        }
        snapshot = data
        if selection.isEmpty { selection = (data.clocks.first { $0.imu != nil } ?? data.clocks.first)?.id ?? "" }
        let now = Date()
        receipt = now
        if !clockOnly && (connected || selection == "card") { sky.ingest(data, now: now) }
        sensors.ingest(device?.sensors, sampled: data.sampled, now: now)
        let time = Date.now.formatted(date:.omitted,time:.standard)
        for item in data.clocks {
            if clockOnly { continue }
            guard item.epochPlausible else {
                history[item.id] = []
                priorLocks.removeValue(forKey:item.id)
                tripped.remove(item.id)
                continue
            }
            // Derive the sample instant from the host bracket. Network delay varies independently.
            let instant = (Double(item.epoch) - Double(item.phase)) / 1e9
            let sample = Point(time:instant,ns:corrected(item))
            var buffer = history[item.id] ?? []
            if let previous=buffer.last, previous.time >= instant { buffer.removeAll() }
            buffer.append(sample)
            history[item.id] = Array(buffer.suffix(1800))
            let outside = abs(sample.ns) > threshold
            if alerts && outside && !tripped.contains(item.id) {
                alarms.insert("\(time)  \(item.name) crossed \(duration(threshold))",at:0)
            }
            if outside { tripped.insert(item.id) } else { tripped.remove(item.id) }
            if alerts && item.locked == false && priorLocks[item.id] == true {
                alarms.insert("\(time)  \(item.name) lost lock",at:0)
            }
            priorLocks[item.id] = item.locked
        }
        alarms = Array(alarms.prefix(100))
    }

    func stream(view: CardViewRequest) async {
        guard !Task.isCancelled else { return }
        if connected && view == .sky { sky.restart() }
        sequence += 1
        let run=sequence
        var attempts = 0
        while !Task.isCancelled && run == sequence {
            if paused { return }
            if skyRetry { attempts = 0; skyRetry = false }
            if let connection=session {
                if atomicRequested {
                    let generation = instrumentGeneration
                    let card = selection
                    atomicRequested = false
                    defer { if generation == instrumentGeneration { readingAtomic = false } }
                    do {
                        let sample = try await connection.readAtomic(card: card)
                        guard !Task.isCancelled, run == sequence, session === connection, !paused else { return }
                        guard generation == instrumentGeneration, selection == card else { continue }
                        atomic = sample
                        atomicDate = .now
                    } catch {
                        if !Task.isCancelled && generation == instrumentGeneration {
                            atomicProblem = (error as? StudioIssue)?.errorDescription ?? "No verified reply from the clock."
                        }
                    }
                    continue
                }
                let card = selection
                let target = source
                if clockOnly && view != .mro50 {
                    status = "Atomic only"
                    return
                }
                do {
                    let supported = snapshot.direct && snapshot.telemetry == true
                    let route = target?.request(supported ? view : .standard) ?? .standard
                    let value = try await connection.fetch(view: route)
                    guard !Task.isCancelled,run == sequence,session === connection,!paused,card == selection else { return }
                    if let target, !target.matches(value) {
                        status = "Unavailable"
                        warning = "The host did not return the selected card. Reconnect to refresh the card list."
                        return
                    }
                    accept(value)
                    status = value.clocks.isEmpty && value.satellites.isEmpty ? "No data" : "Live"
                    warning = value.warnings.isEmpty ? nil : value.warnings.joined(separator:" ")
                } catch {
                    guard !Task.isCancelled,run == sequence,session === connection, card == selection else { return }
                    status = "Offline"
                    warning = "No live updates. Check the gateway, local network access and pairing. Previous values may be stale."
                }
            } else {
                accept(.demo(at:Date().timeIntervalSince1970), alerts:false)
            }
            // Drain a buffered first report quickly, even with a long user interval.
            let acquiring = view == .sky && snapshot.direct && snapshot.telemetry == true &&
                status == "Live" && !sky.fresh(at: .now, interval: interval)
            attempts = acquiring ? attempts + 1 : 0
            let delay = !connected || (acquiring && attempts <= 5) ? 1 : interval
            for _ in 0..<(delay * 5) {
                if Task.isCancelled || atomicRequested || skyRetry { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    func persist(_ proposed:[Recording]) throws {
        try JSONEncoder().encode(proposed).write(to:capturesURL,options:[.atomic,.completeFileProtection])
        recordings = proposed
    }
    func save(name:String,points:[Point],summary:PacketSummary?=nil) throws {
        guard points.count >= 2 else { throw StudioIssue("Wait for at least two samples.") }
        guard recordings.count < 100 else { throw StudioIssue("Remove a recording before saving another.") }
        try persist([Recording(id:UUID(),name:name,created:Date(),points:points,packetSummary:summary)]+recordings)
    }
}

func duration(_ ns: Double) -> String {
    let magnitude=abs(ns)
    if magnitude >= 1e9 { return String(format:"%.6f s", ns/1e9) }
    if magnitude >= 1e6 { return String(format:"%.3f ms", ns/1e6) }
    if magnitude >= 1000 { return String(format:"%.3f µs",ns/1000) }
    return String(format:"%.1f ns",ns)
}
