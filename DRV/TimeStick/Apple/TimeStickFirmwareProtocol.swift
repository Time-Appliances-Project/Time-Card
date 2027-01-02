import Foundation

/// The updater protocol is distinct from timing commands and never accepts flash addresses.
struct TimeStickFirmwarePacket: Equatable {
    static let prefix: [UInt8] = [0xf0,0x7d,0x54,0x53,0x4b,4,0x30]
    static let maximumBody = 384
    static let maximumWire = 848
    static let operations: Set<UInt8> = [1,2,0x10,0x11,0x12,0x13,0x14,0x15,0x16,0x17,0x18,0x19,0x1a,0x1b]
    let operation: UInt8
    let requestID: UInt32
    let transferID: UUID
    let body: [UInt8]

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 != 0 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }

    func requestBytes() -> [UInt8]? { wire(response: false) }
    // Used only by the offline peer harness. The installed app transmits requestBytes().
    func responseBytesForReview() -> [UInt8]? { wire(response: true) }
    private func wire(response: Bool) -> [UInt8]? {
        guard Self.operations.contains(operation), requestID != 0, body.count <= Self.maximumBody else { return nil }
        if !response && [0x19,0x1a].contains(operation) && (!body.isEmpty || transferID.uuidString == "00000000-0000-0000-0000-000000000000") { return nil }
        if !response && operation == 0x1b && (body.count != 6 || body[0] & 1 != 0 || body.allSatisfy({ $0 == 0 }) ||
            transferID.uuidString == "00000000-0000-0000-0000-000000000000") { return nil }
        var raw: [UInt8] = [0x54,0x55,0x50,0x31,operation,response ? 1 : 0,
            UInt8(truncatingIfNeeded: body.count), UInt8(body.count >> 8)]
        raw += (0..<4).map { UInt8(truncatingIfNeeded: requestID >> (8 * $0)) }
        var uuid = transferID.uuid
        raw += withUnsafeBytes(of: &uuid) { Array($0) }
        raw += [0,0,0,0] + body
        let crc = Self.checksum(raw)
        raw += (0..<4).map { UInt8(truncatingIfNeeded: crc >> (8 * $0)) }
        return Self.prefix + raw.flatMap { [$0 & 127, $0 >> 7] } + [0xf7]
    }

    static func response(_ bytes: [UInt8]) -> Self? {
        guard bytes.count >= 80, bytes.count <= maximumWire, bytes.count % 2 == 0,
              Array(bytes.prefix(7)) == prefix, bytes.last == 0xf7 else { return nil }
        var raw: [UInt8] = []
        for i in stride(from: 7, to: bytes.count - 1, by: 2) {
            guard bytes[i] < 128, bytes[i + 1] < 2 else { return nil }
            raw.append(bytes[i] | bytes[i + 1] << 7)
        }
        guard Array(raw.prefix(4)) == [0x54,0x55,0x50,0x31], operations.contains(raw[4]), raw[5] == 1,
              raw[28..<32].allSatisfy({ $0 == 0 }) else { return nil }
        let size = Int(raw[6]) | Int(raw[7]) << 8
        guard size <= maximumBody, raw.count == 36 + size else { return nil }
        func uint(_ offset: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(raw[offset + $1]) << (8 * $1) } }
        let requestID = uint(8)
        guard requestID != 0, checksum(Array(raw.prefix(32 + size))) == uint(32 + size) else { return nil }
        let u = raw[12..<28]
        let uuid = UUID(uuid: (u[12],u[13],u[14],u[15],u[16],u[17],u[18],u[19],u[20],u[21],u[22],u[23],u[24],u[25],u[26],u[27]))
        return Self(operation: raw[4], requestID: requestID, transferID: uuid, body: Array(raw[32..<32 + size]))
    }
}

struct TimeStickFirmwareFramer {
    private var partial: [UInt8] = []
    mutating func feed(_ bytes: [UInt8]) -> [TimeStickFirmwarePacket] {
        var packets: [TimeStickFirmwarePacket] = []
        for byte in bytes {
            if byte >= 0xf8 { continue }
            if byte == 0xf0 { partial = [byte]; continue }
            guard !partial.isEmpty else { continue }
            if partial.count >= TimeStickFirmwarePacket.maximumWire || (byte >= 128 && byte != 0xf7) {
                partial.removeAll(keepingCapacity: true); continue
            }
            partial.append(byte)
            if partial.count <= 7 && partial != Array(TimeStickFirmwarePacket.prefix.prefix(partial.count)) {
                partial.removeAll(keepingCapacity: true); continue
            }
            if byte == 0xf7 {
                if let packet = TimeStickFirmwarePacket.response(partial) { packets.append(packet) }
                partial.removeAll(keepingCapacity: true)
            }
        }
        return packets
    }
}

extension TimeStickFirmwarePacket {
    /// An unsupported QUERY can lack image metadata (for example after a RAM boot).
    /// Recognize only its explicit denial and device identity, never capabilities.
    var unavailableDeviceMAC: String? { deniedDeviceMAC(status: 2) }
    var busyDeviceMAC: String? { deniedDeviceMAC(status: 3) }
    private func deniedDeviceMAC(status: UInt8) -> String? {
        guard operation == 1, body.count == 278, body[0] == status, body[1] == 0,
              [1,2].contains(body[2]), body[3] == 0,
              body[4..<8].allSatisfy({ $0 == 0 }) else { return nil }
        let mac = Array(body[32..<38])
        guard mac[0] & 1 == 0, mac.contains(where: { $0 != 0 }) else { return nil }
        return mac.map { String(format: "%02x", $0) }.joined(separator: ":")
    }
    func deviceInfo(observedAtMilliseconds: Double) -> [String: Any]? {
        guard operation == 1, body.count == 278, observedAtMilliseconds.isFinite,
              observedAtMilliseconds >= 0 else { return nil }
        func uint(_ offset: Int, _ count: Int = 4) -> UInt32 {
            (0..<count).reduce(0) { $0 | UInt32(body[offset + $1]) << (8 * $1) }
        }
        func token(_ offset: Int, _ count: Int) -> String? {
            let raw = Array(body[offset..<offset + count])
            let size = raw.firstIndex(of: 0) ?? raw.count
            guard size > 0, raw.dropFirst(size).allSatisfy({ $0 == 0 }),
                  raw.prefix(size).allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || [45,46,95].contains($0) }) else { return nil }
            return String(bytes: raw.prefix(size), encoding: .ascii)
        }
        func hash(_ offset: Int) -> String { body[offset..<offset + 32].map { String(format: "%02x", $0) }.joined() }
        let caps = uint(4), mac = Array(body[32..<38])
        guard uint(0,2) == 0, [1,2].contains(uint(2,2)), caps & ~UInt32(63) == 0,
              (1...98_304).contains(uint(12)), (1...256).contains(uint(16,2)), (1...2048).contains(uint(18,2)),
              body[20] <= 2, body[21] <= 1, body[22] <= 1, body[23] <= 1,
              mac[0] & 1 == 0, mac.contains(where: { $0 != 0 }),
              let serial = token(38,32), let model = token(70,16), let chip = token(86,16),
              let revision = token(102,16), let imageABI = token(118,32), let version = token(150,32) else { return nil }
        return ["serial":serial, "mac":mac.map { String(format: "%02x", $0) }.joined(separator: ":"),
            "model":model, "chip":chip, "hardwareRevision":revision, "imageABI":imageABI, "imageVersion":version,
            "imageSHA256":hash(182), "confirmedImageSHA256":hash(214), "recoveryImageSHA256":hash(246),
            "releaseCounter":uint(24), "confirmedReleaseCounter":uint(28),
            "recoveryIdentityScope":uint(2,2) == 2 ? "resident-chain-v1" : "factory-only-v1",
            "updaterABI":uint(8,2), "bootloaderABI":uint(10,2), "recoveryProtocol":"tstk-ab-v1",
            "recoveryEntry":caps & 32 != 0, "trialConfirmation":caps & 16 != 0, "inactiveSlotStaging":caps & 1 != 0, "atomicActivation":caps & 2 != 0,
            "protectedRecovery":caps & 4 != 0, "trialBootRollback":caps & 8 != 0,
            "rollbackTrigger":body[21] == 0 ? "next-boot" : "watchdog",
            "bootState":["confirmed","trial","rescue"][Int(body[20])],
            "maximumImageBytes":uint(12), "maximumChunkBytes":uint(16,2), "maximumManifestBytes":uint(18,2),
            "timingIdle":body[22] == 1, "cleanupConfirmed":body[23] == 1,
            "observedAtMilliseconds":observedAtMilliseconds]
    }
}
