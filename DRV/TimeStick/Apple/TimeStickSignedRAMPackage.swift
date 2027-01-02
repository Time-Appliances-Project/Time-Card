import Foundation
import CryptoKit
import Security

/// RAM-purpose public keys are admitted independently from persistent updates.
struct TimeStickRAMReleaseTrust {
    private let keys: [String:Data]
    init() { keys = ["timestick-ram-2026-01":Data(base64Encoded:"MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAnCU4aPtPbbhWOf5Y7/JC058MVLxoWKJybbQH//5eJVirJ19M5v8P2r3a6ETDVxNHFFezZowGihHFgX3AmmiSHPiAF5rP7r1u8/HfWPYWyqxEvI5fli+CWl8gqU4O3VN8kO0ExwyCxSfLlq/D/ICe9FK/0RMEzGQh9CIEn1iZ1yvquHBxHGmlJnBCWMAHpIFqDz6846kGfnhnbL/CG/uonfo4gg4f/dNDAn8joyRifj0/OfjZ5Xk6ZEKBRKQKEFltASdG24c5xy4ddyOjjUZsue1qU4dZqyCkxnpmNMSl6SaMpvYt6Yan0onIV2MHvMO/O4QiUwnD25NnzCjrPiFHZde8ihuEHiLkMnMgvgwwBrm7qldCYkyQ9LoYHHbui7uvkTqFZde1YM+RqvlbEryjwN7+DOvFN8UEpcuLYoaoGm42NIzXxCGL7kaoJbZOW9kwwo/p+OOIDTWQDWUV5jvISXx92yrnbbq4aA1W7qMJwSfgzOfDjj+0aNE5od57k1HrAgMBAAE=")!] }
    init(reviewKeys: [String:Data]) { keys = reviewKeys }
    func trustedKeys() -> [[String:Any]] {
        keys.keys.sorted().compactMap { id in
            guard let value=keys[id], TimeStickFirmwareCrypto.normalizedPublicKey(value) != nil else { return nil }
            return ["keyId":id,"algorithm":"rsa-pss-sha256-3072","signatureBytes":384]
        }
    }
    func prepare(_ json: String, appVersion: String) throws -> TimeStickRAMLoadInput {
        try TimeStickRAMLoadInput(json:json,appVersion:appVersion,trustedRAMKeys:keys)
    }
    func verify(keyId: String, algorithm: String, messageBase64: String, signatureBase64: String) -> Bool {
        let limit=TimeStickSignedRAMPackage.domain.count+2048
        guard algorithm=="rsa-pss-sha256-3072",messageBase64.utf8.count<=((limit+2)/3)*4,
              let message=Data(base64Encoded:messageBase64),message.base64EncodedString()==messageBase64,message.count<=limit,
              message.count>TimeStickSignedRAMPackage.domain.count,message.starts(with:TimeStickSignedRAMPackage.domain),
              signatureBase64.utf8.count==512,let proof=Data(base64Encoded:signatureBase64),proof.count==384,proof.base64EncodedString()==signatureBase64,
              let encoded=keys[keyId],let normalized=TimeStickFirmwareCrypto.normalizedPublicKey(encoded),
              let key=SecKeyCreateWithData(normalized as CFData,[kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPublic] as CFDictionary,nil),
              SecKeyIsAlgorithmSupported(key,.verify,.rsaSignatureMessagePSSSHA256) else { return false }
        return SecKeyVerifySignature(key,.rsaSignatureMessagePSSSHA256,message as CFData,proof as CFData,nil)
    }
}

/// User-selected board identity is separate from the generic signed payload.
struct TimeStickRAMExpectedDevice {
    let mac: [UInt8], serial: String
    init(_ fields: [String:String]) throws {
        guard fields.keys.sorted()==["mac","serial"],let address=fields["mac"],let serial=fields["serial"],
              address.range(of:"^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$",options:.regularExpression)==address.startIndex..<address.endIndex,
              serial.utf8.count<=31,serial.range(of:"^[A-Za-z0-9][A-Za-z0-9._-]*$",options:.regularExpression)==serial.startIndex..<serial.endIndex else {
            throw TimeStickRAMError("Select a valid Time Stick identity before loading signed RAM firmware.")
        }
        let bytes=address.split(separator:":").compactMap {UInt8($0,radix:16)}
        guard bytes.count==6,bytes[0]&1==0,bytes.contains(where:{$0 != 0}) else {throw TimeStickRAMError("Invalid selected Time Stick hardware address.")}
        self.mac=bytes;self.serial=serial
    }
}

/// The signed wrapper is an explicit local input. Catalog dispatch remains separate.
enum TimeStickRAMLoadInput {
    case pinned(TimeStickRAMImage)
    case signed(TimeStickSignedRAMPackage, appVersion: String)
    init(json: String, appVersion: String, trustedRAMKeys: [String:Data] = [:]) throws {
        guard json.utf8.count <= 110_000, let fields = try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any] else {
            throw TimeStickRAMError("Invalid RAM firmware input.")
        }
        if fields["format"] as? String == "timestick-signed-ram-v1" {
            guard fields.keys.sorted() == ["format","packageBase64"], let encoded = fields["packageBase64"] as? String,
                  encoded.utf8.count <= ((TimeStickSignedRAMPackage.maximumBytes+2)/3)*4,
                  let data = Data(base64Encoded:encoded), data.base64EncodedString() == encoded else {
                throw TimeStickRAMError("Invalid signed RAM package encoding.")
            }
            let package = try TimeStickSignedRAMPackage(container:data,trustedRAMKeys:trustedRAMKeys)
            try package.requireAppVersion(appVersion); self = .signed(package,appVersion:appVersion)
        } else { self = .pinned(try TimeStickRAMImage(json:json)) }
    }
    var summary: [String:Any] {
        switch self {
        case .pinned(let image): return image.summary
        case .signed(let package,_): return ["mac":"","version":package.manifest.versionBytes.map { String(format:"%02x",$0) }.joined(),
            "sha256":package.manifest.payloadSHA256.map { String(format:"%02x",$0) }.joined(), "bytes":package.payload.count,"storage":"ram",
            "packageKind":"signed","imageVersion":package.manifest.imageVersion,"hardwareRevision":package.manifest.hardwareRevision,"imageABI":package.manifest.imageABI]
        }
    }
}

/// Independent RAM release purpose. The empty default admits no production image.
struct TimeStickSignedRAMPackage {
    static let domain = Data("TimeStick RAM firmware package v1\n".utf8)
    static let maximumBytes = 16 + 2048 + 384 + 0x12000
    let manifest: TimeStickSignedRAMManifest
    let manifestBytes: [UInt8]
    let manifestHash: [UInt8]
    let signature: [UInt8]
    let payload: [UInt8]

    init(container: Data, trustedRAMKeys: [String: Data] = [:]) throws {
        guard container.count >= 17, container.count <= Self.maximumBytes else { throw TimeStickRAMError("Signed RAM package exceeds its size limit.") }
        let bytes = Array(container), length = Int(TimeStickRAMPacket.uint(bytes, 8)), signatureLength = Int(bytes[12]) | Int(bytes[13]) << 8
        guard Array(bytes.prefix(8)) == Array("TSTKRM01".utf8), (1...2048).contains(length), signatureLength == 384,
              bytes[14] == 0, bytes[15] == 0, 16 + length + signatureLength < bytes.count else {
            throw TimeStickRAMError("Select a valid signed RAM package, not a persistent update or raw image.")
        }
        let manifestData = Data(bytes[16..<16 + length]), parsed = try TimeStickSignedRAMManifest(bytes: manifestData)
        let proof = Data(bytes[16 + length..<16 + length + 384])
        guard let encoded = trustedRAMKeys[parsed.keyId], let normalized = TimeStickFirmwareCrypto.normalizedPublicKey(encoded),
              let key = SecKeyCreateWithData(normalized as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePSSSHA256),
              SecKeyVerifySignature(key, .rsaSignatureMessagePSSSHA256, (Self.domain + manifestData) as CFData, proof as CFData, nil) else {
            throw TimeStickRAMError("The RAM release signature or signing key is not trusted.")
        }
        let contents = Array(bytes[(16 + length + 384)...])
        guard contents.count == parsed.payloadLength, Array(SHA256.hash(data: Data(contents))) == parsed.payloadSHA256,
              Array(contents[parsed.codeLength..<parsed.codeLength + 4]) == parsed.versionBytes else {
            throw TimeStickRAMError("Signed RAM payload hash, length or version differs from its manifest.")
        }
        manifest = parsed; manifestBytes = Array(manifestData); manifestHash = Array(SHA256.hash(data: manifestData))
        signature = Array(proof); payload = contents
    }

    func requireAppVersion(_ version: String) throws {
        guard let value = TimeStickSignedRAMManifest.appVersion(version), let minimum = TimeStickSignedRAMManifest.appVersion(manifest.minimumAppVersion),
              !value.lexicographicallyPrecedes(minimum) else { throw TimeStickRAMError("Update Time Card Studio before loading this RAM release.") }
    }
    func transferManifest(mac: [UInt8]) throws -> [UInt8] {
        guard mac.count == 6, mac[0] & 1 == 0, mac.contains(where: { $0 != 0 }) else { throw TimeStickRAMError("Invalid Time Stick hardware address.") }
        return mac + TimeStickRAMPacket.little(UInt32(manifest.codeLength)) + TimeStickRAMPacket.little(UInt32(manifest.dataLength)) +
            TimeStickRAMPacket.little(UInt32(manifest.bssLength)) + manifest.versionBytes + manifest.payloadSHA256
    }
    /// The pinned TVR1 transfer format remains unchanged after resident authorization.
    func transferImage(mac: [UInt8]) throws -> TimeStickRAMImage {
        let bytes = try transferManifest(mac: mac)
        let json = try JSONSerialization.data(withJSONObject: ["format": "timestick-pinned-ram-v1", "manifestBase64": Data(bytes).base64EncodedString(), "payloadBase64": Data(payload).base64EncodedString()])
        return try TimeStickRAMImage(json: String(decoding: json, as: UTF8.self))
    }
}

struct TimeStickSignedRAMManifest {
    let hardwareRevision: String, imageABI: String, imageVersion: String, keyId: String, minimumAppVersion: String
    let packageId: UUID
    let minimumBootloaderABI: UInt16, minimumRAMLoaderABI: UInt16, releaseCounter: UInt32
    let codeLength: Int, dataLength: Int, bssLength: Int, payloadLength: Int
    let versionBytes: [UInt8], payloadSHA256: [UInt8]
    private static let fields = ["bssLength", "channel", "chip", "codeLength", "dataLength", "hardwareRevision", "imageABI", "imageVersion", "keyId", "minimumAppVersion", "minimumBootloaderABI", "minimumRAMLoaderABI", "model", "packageId", "payloadKind", "payloadLength", "payloadSHA256", "releaseCounter", "releaseNotes", "schemaVersion", "signatureAlgorithm", "versionBytes"]
    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) == text.startIndex..<text.endIndex }
    static func appVersion(_ value: String) -> [Int]? {
        guard matches(value, "^(0|[1-9][0-9]{0,4})\\.(0|[1-9][0-9]{0,4})\\.(0|[1-9][0-9]{0,4})$") else { return nil }
        return value.split(separator: ".").compactMap { Int($0) }
    }
    private static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 34: out += "\\\""
            case 92: out += "\\\\"
            case 9: out += "\\t"
            case 10: out += "\\n"
            case 13: out += "\\r"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
    fileprivate init(bytes: Data) throws {
        guard (1...2048).contains(bytes.count), String(data: bytes, encoding: .utf8) != nil,
              let m = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], m.keys.sorted() == Self.fields else {
            throw TimeStickRAMError("Invalid signed RAM manifest fields or UTF-8.")
        }
        func text(_ name: String) throws -> String {
            guard let value = m[name] as? String else { throw TimeStickRAMError("Invalid RAM manifest string.") }; return value
        }
        func number(_ name: String, _ minimum: Int, _ maximum: Int) throws -> Int {
            guard let n = m[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
                  n.doubleValue >= Double(minimum), n.doubleValue <= Double(maximum), n.doubleValue.rounded(.towardZero) == n.doubleValue else {
                throw TimeStickRAMError("Invalid RAM manifest integer.")
            }
            return n.intValue
        }
        func token(_ name: String, _ maximum: Int) throws -> String {
            let value = try text(name)
            guard value.utf8.count <= maximum, Self.matches(value, "^[A-Za-z0-9][A-Za-z0-9._-]*$") else { throw TimeStickRAMError("Invalid RAM manifest identifier.") }; return value
        }
        func hexadecimal(_ name: String, _ count: Int) throws -> [UInt8] {
            let value = try text(name)
            guard value.utf8.count == count * 2, Self.matches(value, "^[0-9a-f]+$") else { throw TimeStickRAMError("Invalid RAM manifest hexadecimal value.") }
            let b = Array(value.utf8)
            return stride(from: 0, to: b.count, by: 2).map { UInt8(String(decoding: b[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
        }
        guard try text("model") == "TimeStick3", try text("chip") == "AX88279A", try text("payloadKind") == "volatile-code-data",
              try text("signatureAlgorithm") == "rsa-pss-sha256-3072", try number("schemaVersion", 1, 1) == 1,
              try ["stable", "beta"].contains(text("channel")) else { throw TimeStickRAMError("Unsupported signed RAM manifest purpose or schema.") }
        hardwareRevision = try token("hardwareRevision", 15); imageABI = try token("imageABI", 31)
        imageVersion = try token("imageVersion", 31); keyId = try token("keyId", 64); minimumAppVersion = try text("minimumAppVersion")
        let id = try text("packageId")
        guard Self.appVersion(minimumAppVersion) != nil, Self.matches(id, "^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"), let uuid = UUID(uuidString: id) else { throw TimeStickRAMError("Invalid RAM package or app version.") }
        packageId = uuid; minimumBootloaderABI = UInt16(try number("minimumBootloaderABI", 0, 65535)); minimumRAMLoaderABI = UInt16(try number("minimumRAMLoaderABI", 2, 65535))
        releaseCounter = UInt32(try number("releaseCounter", 1, Int(UInt32.max)))
        codeLength = try number("codeLength", 132, 0x11000); dataLength = try number("dataLength", 4, 0x1000)
        bssLength = try number("bssLength", dataLength, 0x3400); payloadLength = try number("payloadLength", codeLength + dataLength, codeLength + dataLength)
        versionBytes = try hexadecimal("versionBytes", 4); payloadSHA256 = try hexadecimal("payloadSHA256", 32)
        let notes = try text("releaseNotes")
        guard codeLength % 4 == 0, dataLength % 4 == 0, notes.utf8.count <= 512,
              !notes.unicodeScalars.contains(where: { ($0.value < 32 && ![9,10,13].contains($0.value)) || (127...159).contains($0.value) }) else { throw TimeStickRAMError("Invalid RAM memory layout or release notes.") }
        let canonical = "{" + Self.fields.map { name in
            Self.quoted(name) + ":" + ((m[name] as? String).map(Self.quoted) ?? String((m[name] as! NSNumber).int64Value))
        }.joined(separator: ",") + "}"
        guard Data(canonical.utf8) == bytes else { throw TimeStickRAMError("RAM manifest is not canonically encoded.") }
    }
}
