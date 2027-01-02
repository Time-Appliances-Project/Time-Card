import Foundation

/// Use from one serial queue. Reports remain byte-for-byte intact in the app container.
final class TimeStickMIDIRunStore {
    struct Limits {
        var runs = 20
        var totalBytes = 32 * 1024 * 1024
        var fileBytes = 16 * 1024 * 1024
    }
    private let directory: URL
    private let limits: Limits
    private let manager = FileManager.default

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("TimeCardStudio/TimeStick/Runs", isDirectory: true), limits: Limits = Limits()) {
        precondition(limits.runs > 0 && limits.fileBytes > 0 && limits.totalBytes >= limits.fileBytes)
        self.directory = directory
        self.limits = limits
    }

    /// Heartbeat-only sessions are deliberately not archived and cannot replace measured runs.
    @discardableResult func save(_ data: Data) throws -> Bool {
        let report = try decode(data)
        guard !report.samples.isEmpty else { return false }
        try prepareDirectory()
        let url = try file(report.id)
        if manager.fileExists(atPath: url.path) { try requireRegularFile(url) }
        try data.write(to: url, options: .atomic)
        try prune(preserving: url)
        return true
    }

    /// Corrupt and incomplete entries do not prevent access to healthy saved runs.
    func list() throws -> [[String: Any]] {
        guard manager.fileExists(atPath: directory.path) else { return [] }
        try requireDirectory()
        return try entries().compactMap { entry -> (Date, [String: Any])? in
            guard let data = try? readBounded(entry.url), let report = try? decode(data),
                  !report.samples.isEmpty, report.id == entry.url.deletingPathExtension().lastPathComponent else { return nil }
            var summary: [String: Any] = ["id": report.id, "startedAt": report.startedAt,
                "sampleCount": report.samples.count, "uniqueExchanges": report.uniqueExchanges, "bytes": data.count]
            if let role=report.firmwareRole {summary["firmwareRole"]=role}
            if let mac = report.samples.last?["mac"] as? String { summary["deviceMAC"] = mac }
            return (report.date, summary)
        }.sorted { $0.0 > $1.0 }.prefix(limits.runs).map { $0.1 }
    }

    func read(id: String) throws -> [String: Any] {
        let url = try file(id)
        try requireDirectory()
        let data = try readBounded(url)
        let report = try decode(data)
        guard report.id == url.deletingPathExtension().lastPathComponent, !report.samples.isEmpty,
              let json = String(data: data, encoding: .utf8) else { throw error("Saved run is invalid or incomplete.") }
        return ["fileName": "timestick-\(report.id).json", "json": json]
    }

    private struct Report {
        let id: String
        let startedAt: String
        let date: Date
        let uniqueExchanges: Int
        let samples: [[String: Any]]
        let firmwareRole: String?
    }
    private func decode(_ data: Data) throws -> Report {
        guard data.count <= limits.fileBytes else { throw error("Saved run exceeds the storage limit.") }
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["schemaVersion"] as? Int == 1, value["source"] as? String == "hardware",
              let rawID = value["sessionID"] as? String, let id = canonicalID(rawID),
              let startedAt = value["startedAt"] as? String,
              let date = ISO8601DateFormatter().date(from: startedAt),
              let uniqueExchanges = value["uniqueExchanges"] as? Int, uniqueExchanges >= 0 else { throw error("Saved run has an unsupported or invalid format.") }
        let role=value["firmwareRole"] as? String,gm=role=="HardwareGM" || role=="DualRole"
        guard role==nil || gm else {throw error("Saved run role is unsupported.")}
        guard let follower=value["samples"] as? [[String:Any]],follower.count<=12000,
              uniqueExchanges>=follower.count,follower.allSatisfy({$0["kind"] as? String == "exchange" && $0["flags"] as? Int == 31 && $0["hardwareTimestampClaims"] as? Bool == true}) else {throw error("Saved follower measurements are invalid.")}
        var snapshots:[[String:Any]]=[]
        if gm {
            guard let rows=value["grandmasterRecords"] as? [[String:Any]],rows.count+follower.count<=12000,
                  let unique=value["uniqueGrandmasterSnapshots"] as? Int,unique>=rows.count,
                rows.allSatisfy({ row in
                    guard row["kind"] as? String == "grandmaster",row["profile"] as? String == "HardwareGM",row["hardwareTimestampClaims"] as? Bool == true,
                          let flags=row["flags"] as? Int,(0...15).contains(flags),flags&12 != 0,
                          let raw=row["rawPayloadHex"] as? String,raw.count==188,raw.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
                          row["t2"]==nil,row["t3"]==nil,row["offsetNanoseconds"]==nil,row["meanPathDelayNanoseconds"]==nil,row["acknowledgedCorrectionPPB"]==nil else {return false}
                    let digits=Array(raw.utf8),bytes=stride(from:0,to:digits.count,by:2).map {UInt8(String(decoding:digits[$0..<$0+2],as:UTF8.self),radix:16)!}
                    guard let decoded=TimeStickMIDIGMTelemetry.decodeRaw(bytes) else {return false}
                    for (key,expected) in decoded.dictionary where key != "receivedAt" {
                        guard let actual=row[key],NSDictionary(dictionary:["value":actual]).isEqual(to:["value":expected]) else {return false}
                    }
                    return true
                }) else {throw error("Saved grandmaster timestamps are invalid.")}
            snapshots=rows
        }
        return Report(id: id, startedAt: startedAt, date: date, uniqueExchanges: uniqueExchanges, samples: follower+snapshots, firmwareRole:role)
    }

    private func canonicalID(_ value: String) -> String? {
        guard let uuid = UUID(uuidString: value), value.count == 36,
              value.caseInsensitiveCompare(uuid.uuidString) == .orderedSame else { return nil }
        return uuid.uuidString
    }
    private func file(_ id: String) throws -> URL {
        guard let canonical = canonicalID(id) else { throw error("Invalid saved-run identifier.") }
        return directory.appendingPathComponent(canonical + ".json")
    }
    private func prepareDirectory() throws {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try requireDirectory()
    }
    private func requireDirectory() throws {
        let properties = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw error("Run storage is unavailable.") }
    }
    private func requireRegularFile(_ url: URL) throws {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw error("Saved run is not a regular file.") }
    }
    private func readBounded(_ url: URL) throws -> Data {
        try requireRegularFile(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limits.fileBytes + 1) ?? Data()
        guard data.count <= limits.fileBytes else { throw error("Saved run exceeds the storage limit.") }
        return data
    }
    private struct Entry { let url: URL; let modified: Date; let size: Int }
    private func entries() throws -> [Entry] {
        try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey,
            .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]).compactMap { url in
            guard url.pathExtension == "json", canonicalID(url.deletingPathExtension().lastPathComponent) != nil,
                  let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]),
                  properties.isRegularFile == true, properties.isSymbolicLink != true else { return nil }
            return Entry(url: url, modified: properties.contentModificationDate ?? .distantPast, size: properties.fileSize ?? 0)
        }
    }
    private func prune(preserving current: URL) throws {
        let candidates = try entries().sorted { $0.modified < $1.modified }
        var count = candidates.count, size = candidates.reduce(0) { $0 + $1.size }
        for entry in candidates where entry.url != current {
            guard count > limits.runs || size > limits.totalBytes else { break }
            try manager.removeItem(at: entry.url)
            count -= 1; size -= entry.size
        }
    }
    private func error(_ message: String) -> NSError {
        NSError(domain: "TimeStickMIDIRunStore", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
