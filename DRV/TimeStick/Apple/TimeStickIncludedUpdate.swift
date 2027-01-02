import Foundation

extension TimeStickFactoryAssets {
    func permitsUpdate(_ info: [String: Any]?, serial: String, mac: String, operation: UInt8, body: Data) -> Bool {
        guard let d = info, release == .current, d["serial"] as? String == serial, d["mac"] as? String == mac,
              d["model"] as? String == "TimeStick3", d["chip"] as? String == "AX88279A",
              d["hardwareRevision"] as? String == "V3", d["imageABI"] as? String == "tstk-rv32-app-v2",
              d["recoveryImageSHA256"] as? String == TimeStickRecoveryCapture.resident71 else { return false }
        let previous = d["confirmedImageSHA256"] as? String, counter = d["confirmedReleaseCounter"] as? UInt32
        let known = (counter == 16 && previous == "e5605d4b8b1b27c37538114d0832eb28645f9325554694cfb2bb13d2d7eb3deb") ||
                    (counter == 21 && previous == "79575c47718f6bb04799a34f52c650c274f1cd083811b5f6c75602706edc35e2") ||
                    (counter == 22 && previous == "7f70c3b0f38cb3ae5f92dfe509ff48cae42f83689ef75174c13cb8084b3619a6")
        guard known else { return false }
        // Automatic reconnect holds the resident before starting the signed
        // transfer. HOLD has its own read-only policy, not slot-write capabilities.
        if operation == 0x19 {
            return body.isEmpty && d["imageSHA256"] as? String == TimeStickRecoveryCapture.resident71 &&
                   TimeStickFirmwarePolicy.canHoldRecovery(d)
        }
        guard TimeStickFirmwarePolicy.capabilitiesPermit(d, operation: operation) else { return false }
        switch operation {
        case 0x18:
            return body.isEmpty && d["imageSHA256"] as? String == previous && d["releaseCounter"] as? UInt32 == counter
        case 0x16:
            return body.isEmpty && d["imageSHA256"] as? String == TSFactoryBytes.sha(payload) &&
                   d["releaseCounter"] as? UInt32 == UInt32(release.counter)
        default:
            guard d["bootState"] as? String == "rescue", d["imageSHA256"] as? String == TimeStickRecoveryCapture.resident71 else { return false }
            switch operation {
            case 0x10:
                return body.count == 4 && TSFactoryBytes.read(body, 0, 2) == UInt64(manifestBytes) && TSFactoryBytes.read(body, 2, 2) == 384
            case 0x11, 0x13:
                let authChunk = operation == 0x11, header = authChunk ? 2 : 4
                guard body.count > header else { return false }
                let offset = Int(TSFactoryBytes.read(body, 0, header)), bytes = authChunk ? auth : payload
                guard offset % 256 == 0, offset < bytes.count else { return false }
                return body.dropFirst(header).elementsEqual(bytes[offset..<min(bytes.count, offset + 256)])
            case 0x12, 0x14, 0x15, 0x17: return body.isEmpty
            default: return false
            }
        }
    }
}

/// A downloaded release grants access only to its authenticated bytes and one
/// observed device baseline. It does not enable the unrestricted updater policy.
struct TimeStickSignedUpdate {
    static let ethernetRecovery = "7890ea8c56e0d8aa859edae74699490a89e3434646f72a87028fa8c5ec024fff"
    let recoveryHash: String
    let packageSHA256: String, imageVersion: String, payloadHash: String
    let serial: String, mac: String, previousHash: String, previousCounter: UInt32, counter: UInt32
    let auth: Data, payload: Data, manifestBytes: Int
    let updaterABI: UInt32, bootloaderABI: UInt32
    static let maximumBytes = 16 + 2048 + 384 + 0x18000

    init(container: Data, device: [String: Any], appVersion: String,
         crypto: TimeStickFirmwareCrypto = TimeStickFirmwareCrypto()) throws {
        func require(_ ok: Bool, _ message: String) throws { try TSFactoryBytes.require(ok, message) }
        try require(container.count >= 16 && container.count <= Self.maximumBytes, "Invalid signed firmware size.")
        let ml = Int(TSFactoryBytes.read(container, 8, 4)), sl = Int(TSFactoryBytes.read(container, 12, 2))
        try require(container.prefix(8) == Data("TSTKFW01".utf8) && ml > 0 && ml <= 2048 && sl == 384 &&
            TSFactoryBytes.read(container, 14, 2) == 0 && container.count == 16 + ml + sl + 0x18000,
            "Select a signed TimeStick V3 update package.")
        let manifest = container.subdata(in: 16..<16 + ml), signature = container.subdata(in: 16 + ml..<16 + ml + sl)
        guard let m = try JSONSerialization.jsonObject(with: manifest) as? [String: Any] else {
            throw TimeStickFactoryError("Invalid firmware manifest.")
        }
        let fields = Set("schemaVersion packageId keyId signatureAlgorithm model chip hardwareRevision imageABI minimumUpdaterABI minimumBootloaderABI imageVersion releaseCounter payloadLength payloadSHA256 payloadKind recoveryProtocol channel minimumAppVersion releaseNotes".split(separator: " ").map(String.init))
        try require(Set(m.keys) == fields && (try JSONSerialization.data(withJSONObject: m, options: [.sortedKeys, .withoutEscapingSlashes])) == manifest,
                    "Firmware metadata must use the canonical signed format.")
        func number(_ name: String) -> UInt32? {
            guard let n = m[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue >= 0, n.doubleValue <= Double(UInt32.max), n.doubleValue.rounded() == n.doubleValue else { return nil }
            return n.uint32Value
        }
        guard let version = m["imageVersion"] as? String, let count = number("releaseCounter"), count > 0,
              let hash = m["payloadSHA256"] as? String, let minimum = m["minimumAppVersion"] as? String,
              let ua = number("minimumUpdaterABI"), let ba = number("minimumBootloaderABI"),
              let key = m["keyId"] as? String, let algorithm = m["signatureAlgorithm"] as? String,
              let id = m["packageId"] as? String, UUID(uuidString: id) != nil,
              number("schemaVersion") == 1, number("payloadLength") == 0x18000,
              m["model"] as? String == "TimeStick3", m["chip"] as? String == "AX88279A",
              m["hardwareRevision"] as? String == "V3", m["imageABI"] as? String == "tstk-rv32-app-v2",
              m["payloadKind"] as? String == "inactive-slot-image", m["recoveryProtocol"] as? String == "tstk-ab-v1",
              ["stable", "beta"].contains(m["channel"] as? String ?? ""),
              version.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$", options: .regularExpression) != nil else {
            throw TimeStickFactoryError("This signed package is incompatible with the V3 updater.")
        }
        func components(_ text: String) -> [Int]? {
            guard text.range(of: "^(0|[1-9][0-9]{0,4})\\.(0|[1-9][0-9]{0,4})\\.(0|[1-9][0-9]{0,4})$", options: .regularExpression) != nil else { return nil }
            return text.split(separator: ".").compactMap { Int($0) }
        }
        guard let currentApp = components(appVersion), let requiredApp = components(minimum), !currentApp.lexicographicallyPrecedes(requiredApp) else {
            throw TimeStickFactoryError("This firmware requires a newer Time Stick workspace.")
        }
        try require(crypto.verify(keyId: key, algorithm: algorithm,
            messageBase64: (TimeStickFirmwareCrypto.domain + manifest).base64EncodedString(), signatureBase64: signature.base64EncodedString()),
            "Firmware signature verification failed.")
        let bytes = container.subdata(in: 16 + ml + sl..<container.count)
        try require(TSFactoryBytes.sha(bytes) == hash, "Firmware payload verification failed.")
        guard let serial = device["serial"] as? String, let mac = device["mac"] as? String,
              serial.range(of: "^[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil,
              mac.range(of: "^[0-9a-f]{2}(:[0-9a-f]{2}){5}$", options: .regularExpression) != nil,
              let previous = device["confirmedImageSHA256"] as? String,
              previous.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let previousCount = device["confirmedReleaseCounter"] as? UInt32, previousCount >= 16,
              count > previousCount || (count == previousCount && previous == hash) else {
            throw TimeStickFactoryError("The update must be newer than the confirmed firmware on this stick.")
        }
        recoveryHash = device["recoveryImageSHA256"] as? String ?? ""
        if recoveryHash == Self.ethernetRecovery {
            let pin = TSFactoryBytes.hex(Self.ethernetRecovery)
            try require((previousCount > 72 || (previousCount == 72 && previous == "36c31cbe98223cfe495a80d1aa0e7c8b8b4b435b24f27af8be79958ef30380ce")) &&
                        bytes.count == 0x18000 && bytes.range(of: pin, in: 0x14000..<0x15000) != nil,
                        "The timing firmware must support Ethernet startup.")
        } else {
            try require(recoveryHash == TimeStickRecoveryCapture.resident71, "Unsupported recovery firmware.")
        }
        self.serial = serial; self.mac = mac; previousHash = previous; previousCounter = previousCount
        counter = count; payloadHash = hash; imageVersion = version; payload = bytes; auth = manifest + signature
        manifestBytes = ml; packageSHA256 = TSFactoryBytes.sha(container); updaterABI = ua; bootloaderABI = ba
        try require(matches(device), "The connected stick has incompatible recovery firmware or unfinished timing cleanup.")
        let state = device["bootState"] as? String, running = device["imageSHA256"] as? String
        try require((state == "confirmed" && running == previous && device["releaseCounter"] as? UInt32 == previousCount) ||
                    (state == "rescue" && running == recoveryHash) ||
                    (state == "trial" && running == hash && device["releaseCounter"] as? UInt32 == count),
                    "Firmware status does not match this update and its confirmed baseline.")
    }

    private func matches(_ d: [String: Any]) -> Bool {
        d["serial"] as? String == serial && d["mac"] as? String == mac &&
        d["model"] as? String == "TimeStick3" && d["chip"] as? String == "AX88279A" &&
        d["hardwareRevision"] as? String == "V3" && d["imageABI"] as? String == "tstk-rv32-app-v2" &&
        d["recoveryImageSHA256"] as? String == recoveryHash &&
        d["recoveryIdentityScope"] as? String == "resident-chain-v1" && d["recoveryProtocol"] as? String == "tstk-ab-v1" &&
        (d["updaterABI"] as? UInt32 ?? 0) >= updaterABI && (d["bootloaderABI"] as? UInt32 ?? 0) >= bootloaderABI &&
        (d["maximumImageBytes"] as? UInt32 ?? 0) >= UInt32(payload.count) &&
        (d["maximumManifestBytes"] as? UInt32 ?? 0) >= UInt32(manifestBytes) &&
        (d["maximumChunkBytes"] as? UInt32 ?? 0) >= 256 &&
        d["timingIdle"] as? Bool == true && d["cleanupConfirmed"] as? Bool == true &&
        d["confirmedImageSHA256"] as? String == previousHash && d["confirmedReleaseCounter"] as? UInt32 == previousCounter
    }

    func permits(_ info: [String: Any]?, operation: UInt8, body: Data) -> Bool {
        guard let d = info, matches(d) else { return false }
        if counter <= previousCounter {
            #if targetEnvironment(macCatalyst) || os(macOS)
            guard counter == previousCounter, payloadHash == previousHash, body.isEmpty,
                  packageSHA256 == "bde93def7272fb5835b8e7b80901c1af37d8db00aa71a8e38a8150471409caf1" else { return false }
            if operation == 0x18 {
                return recoveryHash == TimeStickRecoveryCapture.resident71 &&
                    d["imageSHA256"] as? String == previousHash && d["releaseCounter"] as? UInt32 == counter &&
                    TimeStickFirmwarePolicy.capabilitiesPermit(d, operation: operation)
            }
            return (operation == 0x19 || operation == 0x1a) && d["imageSHA256"] as? String == recoveryHash &&
                TimeStickFirmwarePolicy.capabilitiesPermit(d, operation: 0x1a)
            #else
            return false
            #endif
        }
        if operation == 0x19 {
            return body.isEmpty && d["imageSHA256"] as? String == recoveryHash && TimeStickFirmwarePolicy.canHoldRecovery(d)
        }
        guard TimeStickFirmwarePolicy.capabilitiesPermit(d, operation: operation) else { return false }
        switch operation {
        case 0x18: return body.isEmpty && d["imageSHA256"] as? String == previousHash && d["releaseCounter"] as? UInt32 == previousCounter
        case 0x16: return body.isEmpty && d["imageSHA256"] as? String == payloadHash && d["releaseCounter"] as? UInt32 == counter
        default:
            guard d["bootState"] as? String == "rescue", d["imageSHA256"] as? String == recoveryHash else { return false }
            switch operation {
            case 0x10: return body.count == 4 && TSFactoryBytes.read(body, 0, 2) == UInt64(manifestBytes) && TSFactoryBytes.read(body, 2, 2) == 384
            case 0x11, 0x13:
                let header = operation == 0x11 ? 2 : 4, bytes = operation == 0x11 ? auth : payload
                guard body.count > header else { return false }
                let offset = Int(TSFactoryBytes.read(body, 0, header))
                return offset % 256 == 0 && offset < bytes.count && body.dropFirst(header).elementsEqual(bytes[offset..<min(bytes.count, offset + 256)])
            case 0x12, 0x14, 0x15, 0x17: return body.isEmpty
            default: return false
            }
        }
    }
}
