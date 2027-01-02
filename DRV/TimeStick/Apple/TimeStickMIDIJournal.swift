import Foundation

/// Called under the receiver lock. Delivery time is recorded separately from PTP time.
struct TimeStickMIDIJournal {
    let id = UUID().uuidString
    let startedAt = ISO8601DateFormatter().string(from: Date())
    private var entries: [[String: Any]] = []
    private var head = 0
    var exchanges: [[String: Any]] { recentExchanges(limit: Self.capacity) }
    func recentExchanges(limit: Int) -> [[String: Any]] {
        let count=min(max(0,limit),entries.count), skip=entries.count-count
        return (0..<count).map { entries[(head+skip+$0)%entries.count] }
    }
    private(set) var uniqueCount = 0
    private(set) var repeats = 0
    private(set) var conflicts = 0
    private(set) var dropped = 0
    private(set) var lastMeasurement: TimeInterval?
    private var fingerprints: [String: [UInt8]] = [:]
    private var keys: [String] = []
    private var origin: TimeInterval?
    private var generation: UInt64?
    private var generationOrigin: TimeInterval = 0
    var lastRelativeSeconds: TimeInterval? {
        guard let origin, let lastMeasurement else { return nil }
        return lastMeasurement - origin
    }
    static let capacity = 12000

    mutating func receive(_ row: TimeStickMIDITelemetry, at now: TimeInterval) {
        guard row.flags == 31 else { return }
        let key = row.bytes[4..<16].map { String(format: "%02x", $0) }.joined() + ":" +
            row.bytes[26..<70].map { String(format: "%02x", $0) }.joined()
        let fingerprint = Array(row.bytes[26..<94])
        if let previous = fingerprints[key] {
            if previous == fingerprint { repeats += 1 } else { conflicts += 1 }
            return
        }
        origin = origin ?? now
        let runGeneration = row.uint(12, 4)
        if runGeneration != generation {
            generation = runGeneration
            generationOrigin = now
        }
        lastMeasurement = now
        uniqueCount += 1
        var value = row.dictionary
        value["relativeSeconds"] = now - origin!
        value["runElapsedSeconds"] = now - generationOrigin
        value["receivedMonotonicNanoseconds"] = String(UInt64(now * 1e9))
        if entries.count < Self.capacity {
            entries.append(value);keys.append(key)
        } else {
            fingerprints.removeValue(forKey:keys[head]);entries[head]=value;keys[head]=key
            head=(head+1)%Self.capacity;dropped+=1
        }
        fingerprints[key] = fingerprint
    }

    func metadata(now: TimeInterval) -> [String: Any] {
        var value: [String: Any] = ["sessionID": id, "startedAt": startedAt,
            "uniqueExchanges": uniqueCount, "repeatedMeasurements": repeats,
            "conflictingMeasurements": conflicts, "droppedExchanges": dropped]
        if let lastMeasurement { value["lastMeasurementAgeSeconds"] = max(0, now - lastMeasurement) }
        return value
    }

    func report(frames: Int, connected: Bool, source: String?, now: TimeInterval) -> [String: Any] {
        var value = metadata(now: now)
        value.merge(["schemaVersion": 1, "transport": "USB MIDI telemetry", "source": "hardware",
            "frames": frames, "monitorConnected": connected, "commandsSupported": false,
            "synchronizationLockVerified": false, "hardwareShutdownVerified": false,
            "referenceTimestampProvenance": "Reported by peer; hardware accuracy not established",
            "timeAxis": "Host monotonic receipt of unique completed exchanges, not packet arrival time",
            "samples": exchanges]) { _, new in new }
        if let source { value["sourceName"] = source }
        return value
    }
}

/// Bounded, ordered snapshots with raw payloads for independent timestamp review.
struct TimeStickMIDIGMJournal {
    private var rows: [[String:Any]] = []
    private var origin: TimeInterval?
    private var lastArrival: TimeInterval?
    private var head=0
    private var fingerprint: [UInt8]?
    private var latest: [String:Any]?
    private(set) var total=0
    private(set) var dropped=0
    private(set) var repeats=0
    mutating func receive(_ row: TimeStickMIDIGMTelemetry, at now: TimeInterval) {
        origin=origin ?? now;lastArrival=now
        var value=row.dictionary;value["relativeSeconds"]=now-origin!;value["receivedMonotonicNanoseconds"]=String(UInt64(now*1e9))
        latest=value
        guard row.bytes[10]&12 != 0 else {return}
        let identity=Array(row.bytes[10..<16])+Array(row.bytes[26..<84])
        if identity==fingerprint {repeats+=1;return}
        fingerprint=identity;total+=1
        if rows.count<12000 {rows.append(value)} else {rows[head]=value;head=(head+1)%rows.count;dropped+=1}
    }
    func snapshots(limit: Int) -> [[String:Any]] {
        let count=min(max(0,limit),rows.count),skip=rows.count-count
        return (0..<count).map {rows[(head+skip+$0)%rows.count]}
    }
    func summary(now: TimeInterval, limit: Int=600) -> [String:Any] {
        var value: [String:Any]=["snapshots":snapshots(limit:limit),"uniqueSnapshots":total,"repeatedSnapshots":repeats,"droppedSnapshots":dropped,
            "timestampProvenance":"T1 and T4 are independent local MAC hardware timestamps; DMA completions are not timestamps"]
        if let latest {value["latest"]=latest}
        if let lastArrival {value["ageSeconds"]=max(0,now-lastArrival)}
        return value
    }
}
