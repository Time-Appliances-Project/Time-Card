import Foundation
import CryptoKit

struct TimeStickFactoryError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum TSFactoryBytes {
    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw TimeStickFactoryError(message) }
    }
    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func read(_ data: Data, _ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | UInt64(data[offset + $1]) << (8 * $1) }
    }
    static func write(_ data: inout Data, _ offset: Int, _ value: UInt64, _ count: Int) {
        for i in 0..<count { data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    static func put(_ data: inout Data, _ offset: Int, _ bytes: Data) { data.replaceSubrange(offset..<offset + bytes.count, with: bytes) }
    static func slice(_ data: Data, _ range: Range<Int>) -> Data { data.subdata(in: range) }
    static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data { crc ^= UInt16(byte) << 8; for _ in 0..<8 { crc = (crc << 1) ^ (crc & 0x8000 == 0 ? 0 : 0x1021) } }
        return crc
    }
    static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) } }
        return ~crc
    }
    static func sum16(_ data: Data) -> UInt16 {
        var sum: UInt64 = 0
        for at in stride(from: 0, to: data.count, by: 2) { sum += read(data, at, 2) }
        while sum >> 16 != 0 { sum = (sum & 65535) + (sum >> 16) }
        return UInt16(sum)
    }
    static func hex(_ value: String) -> Data {
        var data = Data(); var start = value.startIndex
        while start < value.endIndex { let end = value.index(start, offsetBy: 2); data.append(UInt8(value[start..<end], radix: 16)!); start = end }
        return data
    }
    static func uuid(_ value: UUID) -> Data { var bytes = value.uuid; return withUnsafeBytes(of: &bytes) { Data($0) } }
    static func padded(_ data: Data) -> Data { data + Data(repeating: 255, count: (64 - data.count % 64) % 64) }
}

final class TimeStickFactoryResourceBundle: NSObject {}

enum TimeStickFactoryRelease: String, CaseIterable {
    case legacy71 = "71"
    case legacy731 = "73.1"
    case legacy74 = "74"
    case current = "75"

    var counter: UInt64 {
        switch self { case .legacy71: return 16; case .legacy731: return 21; case .legacy74: return 22; case .current: return 23 }
    }
    var revision: String {
        switch self { case .legacy71: return "01027fb1"; case .legacy731: return "01027fb4"; case .legacy74: return "01027fb5"; case .current: return "01027fb6" }
    }
    init?(revision: String) {
        guard let release = Self.allCases.first(where: { $0.revision == revision }) else { return nil }
        self = release
    }
}

struct TimeStickFactoryAssets {
    let release: TimeStickFactoryRelease
    let residentCode: Data, residentData: Data, timingCode: Data, payload: Data, auth: Data
    let manifestBytes: Int, packageID: UUID, payloadHash: Data
    static let hashes = [
        "timing75-code.bin": "259f3eef17b1dd35783ca74fc178cdc1118caef35c4f3c19fb678b87e8401e34",
        "TimeStick-V3-75.tspkg": "671c2ec566ac42b96cd38c6e435360d539996a8c75fd9ccb0907946810e7e758",
        "resident71-code.bin": "2a5b38df803ac5346af1e07a1f648656115ad7819a0bd16070c093835bc52191",
        "resident71-data.bin": "06d369a68d56ef8dfe7cec6c9c542180b3739365a22e1bb150d93163111da11d",
        "timing71-code.bin": "91088c8750267c6bd2f05aab1e19d07c623bfb318a6e1846a1e4e6ea6a807fed",
        "TimeStick-V3-71.tspkg": "604256d0d0104c2dd5ab98b13194cb463473f76d683065393a3c4211ffe20252",
        "timing74-code.bin": "b9ec0aefd2c73e34e895068b5c3d0563d3abf3daaa82ac8516c357f616cc8d02",
        "TimeStick-V3-74.tspkg": "2a6e5dba81c211a687714f440207da7e5cbf2de0b05fae94f5768f04466ab6e7",
        "timing73.1-code.bin": "95b1842dfc8a9752d782a11102bca17ee3279b353ebc5e14e5c1403656c470a7",
        "TimeStick-V3-73.1.tspkg": "3b57024845ad27d7449faf712b1332d4503c9a68ec1a87b414f08587a5908958",
        "persistent-public.der": "d78d4d386280e26081c21780bf06f796cd2e82c56a0024d6bfe006646dcd4aa5"
    ]
    // Only the package included in this signed Mac app is available to the offline updater.
    static let bundledUpdate = Result { try load() }
    var container: Data {
        var header = Data("TSTKFW01".utf8) + Data(repeating: 0, count: 8)
        TSFactoryBytes.write(&header, 8, UInt64(manifestBytes), 4)
        TSFactoryBytes.write(&header, 12, 384, 2)
        return header + auth + payload
    }

    static func load(directory: URL? = nil, release: TimeStickFactoryRelease = .current) throws -> Self {
        let root: URL
        if let directory { root = directory } else {
            guard let resources = Bundle.main.resourceURL?.appendingPathComponent("TimeStick/FactoryFirmware") else { throw TimeStickFactoryError("The included firmware is missing. Reinstall Time Card Studio.") }
            root = resources
        }
        var files = [String: Data]()
        let codeName = "timing\(release.rawValue)-code.bin", packageName = "TimeStick-V3-\(release.rawValue).tspkg"
        for name in [codeName, packageName, "resident71-code.bin", "resident71-data.bin", "persistent-public.der"] {
            let data = try Data(contentsOf: root.appendingPathComponent(name))
            try TSFactoryBytes.require(TSFactoryBytes.sha(data) == hashes[name], "The included firmware did not pass verification.")
            files[name] = data
        }
        let package = files[packageName]!
        let ml = Int(TSFactoryBytes.read(package, 8, 4)), sl = Int(TSFactoryBytes.read(package, 12, 2))
        try TSFactoryBytes.require(package.prefix(8) == Data("TSTKFW01".utf8) && ml > 0 && ml <= 2048 && sl == 384 && TSFactoryBytes.read(package, 14, 2) == 0 && package.count == 16 + ml + sl + 0x18000, "The included package has an invalid format.")
        let manifest = package.subdata(in: 16..<16 + ml), signature = package.subdata(in: 16 + ml..<16 + ml + sl)
        let payload = package.subdata(in: 16 + ml + sl..<package.count)
        guard let json = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              let id = json["packageId"] as? String, let uuid = UUID(uuidString: id),
              json["releaseCounter"] as? UInt64 == release.counter,
              json["imageVersion"] as? String == "1.0.0-beta.\(release.rawValue)", json["model"] as? String == "TimeStick3",
              json["chip"] as? String == "AX88279A", json["hardwareRevision"] as? String == "V3",
              json["imageABI"] as? String == "tstk-rv32-app-v2", json["payloadSHA256"] as? String == TSFactoryBytes.sha(payload)
        else { throw TimeStickFactoryError("The included package targets different hardware.") }
        let crypto = TimeStickFirmwareCrypto(reviewKeys: ["timestick-persistent-2026-01": files["persistent-public.der"]!])
        try TSFactoryBytes.require(crypto.verify(keyId: "timestick-persistent-2026-01", algorithm: TimeStickFirmwareCrypto.algorithm,
            messageBase64: (TimeStickFirmwareCrypto.domain + manifest).base64EncodedString(), signatureBase64: signature.base64EncodedString()), "Firmware signature verification failed.")
        return Self(release: release, residentCode: TSFactoryBytes.padded(files["resident71-code.bin"]!), residentData: TSFactoryBytes.padded(files["resident71-data.bin"]!),
                    timingCode: files[codeName]!, payload: payload, auth: manifest + signature, manifestBytes: ml,
                    packageID: uuid, payloadHash: Data(SHA256.hash(data: payload)))
    }
}

struct TimeStickFactoryImage {
    typealias B = TSFactoryBytes
    static let size = 0x200000
    static let reserved = [0x50000..<0x52000, 0x60000..<0xa0000, 0xa0000..<0xb5000]
    static let mutable = [0..<68, 0x1000..<0x1044, 0x50000..<0x50080, 0x60000..<0x78000,
                          0x78000..<0x79000, 0x79000..<0x79100, 0xa0000..<0xb3000, 0xb4000..<0xb5000]
    struct Section: Equatable { let offset: Int, count: Int, hash: String }
    static let factory = [
        Section(offset: 0x5000, count: 66816, hash: "e33bd90918a39d18cf0504e566a1cb35e84392e780b29f0fb6c993e723962565"),
        Section(offset: 0x18000, count: 2880, hash: "507222759c8e2f572281f899eabc6314f7a06c33a40d89785f25c7b6a4380ff0"),
        Section(offset: 0x1d000, count: 131072, hash: "c0566bdf6c9dade692c2607d3b9500fdf253c5483a7e2365fd50a3787ee09e33"),
        Section(offset: 0x3d000, count: 32832, hash: "a9134daab8ec6f875df46f41be4d9d9a3f449e0c4ea06592fa3f9340dd899538")
    ]
    static func header(_ flash: Data, at offset: Int = 0) throws -> [Section] {
        try B.require(flash.count == size && [0, 4096].contains(offset), "A complete 2 MiB flash image is required.")
        let h = B.slice(flash, offset..<offset + 68)
        try B.require(B.slice(h, 36..<44) == B.hex("a55a050001090000") && B.sum16(B.slice(h, 0..<44)) == 65535 && B.sum16(B.slice(h, 32..<68)) == 65535,
                      "The stick has an unsupported boot header.")
        let entries = [(0, 4, 4, 8), (12, 16, 2, 18), (44, 48, 4, 52), (56, 60, 2, 54)]
        var sections = [Section]()
        for (start, length, lengthBytes, crc) in entries {
            let a = Int(B.read(h, start, 4)), n = Int(B.read(h, length, lengthBytes))
            try B.require(a >= 0x5000 && n > 0 && a <= size && n <= size - a, "A boot section is outside flash.")
            let bytes = B.slice(flash, a..<a + n)
            try B.require(B.crc16(bytes) == B.read(h, crc, 2), "A boot section failed its checksum.")
            try B.require(sections.allSatisfy { a + n <= $0.offset || $0.offset + $0.count <= a }, "Boot sections overlap.")
            sections.append(Section(offset: a, count: n, hash: B.sha(bytes)))
        }
        return sections
    }
    static func validateFactory(_ image: Data) throws {
        try B.require(try header(image) == factory, "This stick uses a different factory layout. Nothing was installed.")
        try B.require(B.slice(image, 20..<36) == Data(repeating: 0, count: 16) && B.slice(image, 64..<68) == Data(repeating: 0, count: 4), "Unsupported factory security settings.")
        let second = B.slice(image, 0x1000..<0x1044)
        try B.require(second == Data(repeating: 0, count: 68) || second == Data(repeating: 255, count: 68) || second == image.prefix(68), "Unrecognized secondary boot image.")
        for range in reserved { try B.require(image[range].allSatisfy { $0 == 255 }, "The stick is already provisioned or has a partial installation. Its existing data was retained.") }
        let h = B.slice(image, 0x2000..<0x200c)
        if h != Data(repeating: 0, count: 12) && h != Data(repeating: 255, count: 12) && h != Data(repeating: 0, count: 10) + Data([255, 255]) {
            let flags = B.read(h, 2, 2), a = Int(B.read(h, 4, 4)), n = Int(B.read(h, 8, 2)) * 20
            try B.require(B.read(h, 0, 2) == 0x5aa5 && B.sum16(h) == 65535 && flags & ~3 == 0, "Invalid factory parameter header.")
            if flags & 1 != 0 {
                try B.require(n > 0 && n <= 5120 && a >= 0x200c && a <= size && n <= size - a, "Invalid factory parameter allocation.")
                let forbidden = [0..<0x2000] + reserved + factory.map { $0.offset..<$0.offset + $0.count }
                try B.require(forbidden.allSatisfy { a + n <= $0.lowerBound || $0.upperBound <= a }, "Factory parameters overlap the installation area.")
            }
        }
    }
    static func preserved(_ before: Data, _ after: Data) throws {
        try B.require(before.count == size && after.count == size, "Incomplete flash image.")
        var cursor = 0
        for range in mutable {
            try B.require(before[cursor..<range.lowerBound] == after[cursor..<range.lowerBound], "Protected factory data changed.")
            cursor = range.upperBound
        }
        try B.require(before[cursor..<size] == after[cursor..<size], "Protected factory data changed.")
    }
    static func compose(_ first: Data, _ second: Data, assets: TimeStickFactoryAssets, transfer: UUID = UUID()) throws -> Data {
        try B.require(assets.release == .current, "Fresh Time Sticks require the current setup firmware.")
        try B.require(first == second, "The backup reads disagree. Nothing was installed.")
        try validateFactory(first)
        var target = first
        B.put(&target, 0x60000, assets.payload); B.put(&target, 0x78000, assets.auth)
        var slot = Data(repeating: 255, count: 256)
        B.put(&slot, 0, Data("TSTKUP01".utf8)); B.put(&slot, 8, B.uuid(transfer)); B.put(&slot, 24, B.uuid(assets.packageID)); B.put(&slot, 40, assets.payloadHash)
        B.write(&slot, 72, assets.release.counter, 4); B.write(&slot, 76, UInt64(assets.payload.count), 4); B.write(&slot, 80, 1, 4)
        B.put(&slot, 84, Data(repeating: 0, count: 12)); B.write(&slot, 96, UInt64(assets.manifestBytes), 2); B.write(&slot, 98, 384, 2)
        B.write(&slot, 100, UInt64(B.crc32(B.slice(slot, 0..<100))), 4); B.write(&slot, 252, 0, 4); B.put(&target, 0x79000, slot)
        var journal = Data(repeating: 255, count: 128)
        B.put(&journal, 0, Data("TSTKAB02".utf8)); B.write(&journal, 8, 1, 8); B.put(&journal, 16, Data([1, 0, 255, 0]))
        B.write(&journal, 20, assets.release.counter, 4); B.write(&journal, 24, 0, 4); B.put(&journal, 28, assets.payloadHash); B.put(&journal, 60, Data(repeating: 0, count: 32))
        B.write(&journal, 92, 1, 4); B.write(&journal, 96, UInt64(B.crc32(B.slice(journal, 0..<96))), 4); B.write(&journal, 124, 0, 4)
        B.put(&target, 0x50000, journal); B.put(&target, 0xa0000, assets.residentCode); B.put(&target, 0xb4000, assets.residentData)
        var primary = B.slice(first, 0..<68); B.put(&target, 0x1000, primary)
        B.write(&primary, 0, 0xa0000, 4); B.write(&primary, 4, UInt64(assets.residentCode.count), 4); B.write(&primary, 8, UInt64(B.crc16(assets.residentCode)), 2)
        B.write(&primary, 12, 0xb4000, 4); B.write(&primary, 16, UInt64(assets.residentData.count), 2); B.write(&primary, 18, UInt64(B.crc16(assets.residentData)), 2)
        B.write(&primary, 10, 0, 2); B.write(&primary, 10, UInt64(B.sum16(B.slice(primary, 0..<44)) ^ 65535), 2); B.put(&target, 0, primary)
        try preserved(first, target); _ = try header(target)
        try B.require(try header(target, at: 4096) == factory, "Factory fallback verification failed.")
        return target
    }
    static func sectors(_ before: Data, _ after: Data) -> [Int] {
        stride(from: 0, to: size, by: 4096).filter { before[$0..<$0 + 4096] != after[$0..<$0 + 4096] }.sorted {
            let a = $0 == 0 ? 2 : $0 == 4096 ? 1 : 0, b = $1 == 0 ? 2 : $1 == 4096 ? 1 : 0
            return a == b ? $0 < $1 : a < b
        }
    }
    static func verifyInstalled(_ image: Data, assets: TimeStickFactoryAssets) throws -> Int {
        let sections = try header(image)
        try B.require(B.slice(image, sections[0].offset..<sections[0].offset + sections[0].count) == assets.residentCode &&
            B.slice(image, sections[1].offset..<sections[1].offset + sections[1].count) == assets.residentData && (try header(image, at: 4096)) == factory,
            "Installed recovery does not match the included version 71.")
        var records = [UInt64: Data]()
        for a in stride(from: 0x50000, to: 0x52000, by: 128) {
            let r = B.slice(image, a..<a + 128), sequence = B.read(r, 8, 8), counter = B.read(r, 20, 4), trial = B.read(r, 24, 4)
            let stateValid = ([1, 4].contains(r[16]) && r[18] == 255 && trial == 0 && r[60..<92].allSatisfy { $0 == 0 }) ||
                ([2, 3].contains(r[16]) && r[18] <= 1 && r[18] != r[17] && trial > counter && r[60..<92].contains { $0 != 0 })
            guard r.prefix(8) == Data("TSTKAB02".utf8), sequence > 0, counter > 0, r[17] <= 1, r[19] == 0,
                  r[28..<60].contains(where: { $0 != 0 }), stateValid, r[100..<124].allSatisfy({ $0 == 255 }),
                  r[124..<128].allSatisfy({ $0 == 0 }), B.read(r, 96, 4) == B.crc32(B.slice(r, 0..<96)) else { continue }
            try B.require(records[sequence] == nil || records[sequence] == r, "Conflicting boot records.")
            records[sequence] = r
        }
        guard let sequence = records.keys.max(), let r = records[sequence] else { throw TimeStickFactoryError("No confirmed firmware record was found.") }
        try B.require(r[16] == 1 && B.read(r, 20, 4) == assets.release.counter && B.slice(r, 28..<60) == assets.payloadHash, "The confirmed image differs from firmware \(assets.release.rawValue).")
        let slot = 0x60000 + Int(r[17]) * 0x20000
        try B.require(B.slice(image, slot..<slot + 0x18000) == assets.payload && B.slice(image, slot + 0x18000..<slot + 0x18000 + assets.auth.count) == assets.auth, "Installed firmware signature bytes differ.")
        let h = B.slice(image, slot + 0x19000..<slot + 0x19100)
        try B.require(h.prefix(8) == Data("TSTKUP01".utf8) && B.read(h, 252, 4) == 0 && B.read(h, 100, 4) == B.crc32(B.slice(h, 0..<100)) &&
            B.read(h, 72, 4) == assets.release.counter && B.read(h, 76, 4) == assets.payload.count &&
            B.slice(h, 24..<40) == B.uuid(assets.packageID) && B.slice(h, 40..<72) == assets.payloadHash &&
            B.read(h, 96, 2) == assets.manifestBytes && B.read(h, 98, 2) == 384, "Installed slot metadata is invalid.")
        return Int(r[17])
    }
}
