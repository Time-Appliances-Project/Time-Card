import Foundation

struct TimeStickRAMAuthTimeout: LocalizedError {
    var errorDescription: String? { "The RAM bootstrap did not respond in time. Reconnect Time Stick before trying again." }
}
struct TimeStickRAMAuthError: LocalizedError {
    let message: String
    let status: UInt16?
    init(_ message: String, status: UInt16? = nil) { self.message = message; self.status = status }
    var errorDescription: String? { message }
}

/// Resident TBA1 authorization is separate from TVR1's RAM transfer and TUP1 flash updates.
struct TimeStickRAMAuthPacket: Equatable {
    static let prefix: [UInt8] = [0xf0,0x7d,0x54,0x53,0x4b,6,0x41]
    static let operations: Set<UInt8> = [1,2,0x10,0x11,0x12,0x13,0x14,0x15]
    let operation: UInt8, request: UInt32, owner: UUID, body: [UInt8]
    static func short(_ bytes: [UInt8], _ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at+1]) << 8 }
    static func uuidBytes(_ value: UUID) -> [UInt8] { var id = value.uuid; return withUnsafeBytes(of: &id) { Array($0) } }
    func wire(response: Bool = false) -> [UInt8]? {
        let id = Self.uuidBytes(owner)
        guard Self.operations.contains(operation), request != 0, id.contains(where: { $0 != 0 }), body.count <= 160 else { return nil }
        var raw: [UInt8] = [0x54,0x42,0x41,0x31,operation,response ? 1 : 0,UInt8(body.count),0]
        raw += TimeStickRAMPacket.little(request) + id + [0,0,0,0] + body
        raw += TimeStickRAMPacket.little(TimeStickRAMPacket.crc(raw))
        return Self.prefix + raw.flatMap { [$0 & 127,$0 >> 7] } + [0xf7]
    }
    static func decode(_ wire: [UInt8], response: Bool = true) -> Self? {
        guard (80...400).contains(wire.count), wire.count % 2 == 0, Array(wire.prefix(7)) == prefix, wire.last == 0xf7 else { return nil }
        var raw: [UInt8] = []
        for at in stride(from: 7, to: wire.count - 1, by: 2) {
            guard wire[at] < 128, wire[at+1] < 2 else { return nil }; raw.append(wire[at] | wire[at+1] << 7)
        }
        guard Array(raw.prefix(4)) == [0x54,0x42,0x41,0x31], operations.contains(raw[4]), raw[5] == (response ? 1 : 0),
              short(raw,6) <= 160, raw.count == 36 + Int(short(raw,6)), TimeStickRAMPacket.uint(raw,8) != 0,
              raw[12..<28].contains(where: { $0 != 0 }), raw[28..<32].allSatisfy({ $0 == 0 }),
              TimeStickRAMPacket.crc(Array(raw.dropLast(4))) == TimeStickRAMPacket.uint(raw,raw.count-4) else { return nil }
        let b = Array(raw[12..<28]), id = UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
        return Self(operation: raw[4], request: TimeStickRAMPacket.uint(raw,8), owner: id, body: Array(raw[32..<raw.count-4]))
    }
}
struct TimeStickRAMAuthFramer {
    private var partial: [UInt8] = []
    mutating func feed(_ chunk: [UInt8]) -> [TimeStickRAMAuthPacket] {
        var packets: [TimeStickRAMAuthPacket] = []
        for byte in chunk {
            if byte >= 0xf8 { continue }
            if byte == 0xf0 { partial = [byte]; continue }
            guard !partial.isEmpty else { continue }
            if partial.count >= 400 || (byte >= 128 && byte != 0xf7) { partial = []; continue }
            partial.append(byte)
            if partial.count <= 7 && partial != Array(TimeStickRAMAuthPacket.prefix.prefix(partial.count)) { partial = []; continue }
            if byte == 0xf7 { if let packet = TimeStickRAMAuthPacket.decode(partial) { packets.append(packet) }; partial = [] }
        }
        return packets
    }
}

struct TimeStickRAMAuthDevice {
    let mac: [UInt8], serial: String, hardwareRevision: String, imageABI: String
    let residentABI: UInt16, bootloaderABI: UInt16
    let minimumReleaseCounter: UInt32, maximumCodeBytes: UInt32, maximumDataBytes: UInt32, maximumBssBytes: UInt32
    let phase: UInt8, remainingMilliseconds: UInt32, signedRAMSupported: Bool
    private let identity: [UInt8]
    static func successful(_ b: [UInt8]) throws {
        guard b.count >= 2, TimeStickRAMAuthPacket.short(b,0) <= 9 else { throw TimeStickRAMAuthError("Malformed RAM authorization status.") }
        let status = TimeStickRAMAuthPacket.short(b,0)
        guard status == 0 else { throw TimeStickRAMAuthError(status == 9 ? "The device requires a power reset before another load." : "RAM authorization was refused (status \(status)).", status: status) }
    }
    init(_ b: [UInt8]) throws {
        try Self.successful(b)
        guard b.count == 128, TimeStickRAMAuthPacket.short(b,2) == 1, b[4] <= 6, b[5] <= 1,
              TimeStickRAMAuthPacket.short(b,6) == 128, TimeStickRAMPacket.uint(b,8) <= 60000,
              b[5] == 0 || TimeStickRAMPacket.uint(b,12) > 0,
              TimeStickRAMAuthPacket.short(b,16) >= 2, TimeStickRAMAuthPacket.short(b,20) == 2048, TimeStickRAMAuthPacket.short(b,22) == 384,
              (132...0x11000).contains(TimeStickRAMPacket.uint(b,24)), (4...0x1000).contains(TimeStickRAMPacket.uint(b,28)),
              TimeStickRAMPacket.uint(b,32) >= TimeStickRAMPacket.uint(b,28), TimeStickRAMPacket.uint(b,32) <= 0x3400,
              b[36] & 1 == 0, b[36..<42].contains(where: { $0 != 0 }), b[122..<128].allSatisfy({ $0 == 0 }) else {
            throw TimeStickRAMAuthError("Unsupported RAM authorization capabilities.")
        }
        func token(_ at: Int, _ size: Int) throws -> String {
            let raw = Array(b[at..<at+size])
            guard let end = raw.firstIndex(of: 0), end > 0, raw[end...].allSatisfy({ $0 == 0 }),
                  let value = String(bytes: raw[..<end], encoding: .ascii), value.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) == value.startIndex..<value.endIndex else {
                throw TimeStickRAMAuthError("Malformed RAM loader identity.")
            }
            return value
        }
        mac = Array(b[36..<42]); serial = try token(42,32); hardwareRevision = try token(74,16); imageABI = try token(90,32)
        residentABI = TimeStickRAMAuthPacket.short(b,16); bootloaderABI = TimeStickRAMAuthPacket.short(b,18)
        minimumReleaseCounter = TimeStickRAMPacket.uint(b,12); maximumCodeBytes = TimeStickRAMPacket.uint(b,24)
        maximumDataBytes = TimeStickRAMPacket.uint(b,28); maximumBssBytes = TimeStickRAMPacket.uint(b,32)
        phase = b[4]; remainingMilliseconds = TimeStickRAMPacket.uint(b,8); signedRAMSupported = b[5] == 1
        var stable = b; stable[4] = 0; stable.replaceSubrange(8..<12,with:[0,0,0,0]); identity = stable
    }
    func sameIdentity(as other: Self) -> Bool { identity == other.identity }
    var dictionary: [String:Any] {
        ["model":"TimeStick3","chip":"AX88279A","mac":mac.map { String(format:"%02x",$0) }.joined(separator:":"),"serial":serial,
         "hardwareRevision":hardwareRevision,"imageABI":imageABI,"residentABI":Int(residentABI),"bootloaderABI":Int(bootloaderABI),
         "minimumReleaseCounter":Int(minimumReleaseCounter),"maximumCodeBytes":Int(maximumCodeBytes),"maximumDataBytes":Int(maximumDataBytes),
         "maximumBssBytes":Int(maximumBssBytes),"signedRAMSupported":signedRAMSupported,"phase":Int(phase),"remainingMilliseconds":Int(remainingMilliseconds)]
    }
    func requireCompatible(_ m: TimeStickSignedRAMManifest, expectedMAC: [UInt8]?, expectedSerial: String?) throws {
        guard signedRAMSupported, hardwareRevision == m.hardwareRevision, imageABI == m.imageABI, residentABI >= m.minimumRAMLoaderABI,
              bootloaderABI >= m.minimumBootloaderABI, minimumReleaseCounter <= m.releaseCounter,
              maximumCodeBytes >= m.codeLength, maximumDataBytes >= m.dataLength, maximumBssBytes >= m.bssLength,
              expectedMAC == nil || expectedMAC == mac, expectedSerial == nil || expectedSerial == serial else { throw TimeStickRAMAuthError("This RAM release is not admitted for the connected Time Stick.") }
    }
}

struct TimeStickRAMAuthHandoff {
    let owner: UUID, lastRequestID: UInt32, deadline: TimeInterval, image: TimeStickRAMImage
    let remainingMilliseconds: UInt32
    // This acknowledges the transition only, not execution of the new firmware.
    let handoffAcknowledged = true, bootVerified = false
}

/// Transport is injected for qualification; production admission requires an explicit trust policy.
@MainActor final class TimeStickRAMAuthorizationSession {
    typealias Exchange = (TimeStickRAMAuthPacket) async throws -> TimeStickRAMAuthPacket
    private let exchange: Exchange, owner: UUID
    private let cancelled: () -> Bool, now: () -> TimeInterval, progress: (String,Int,Int) -> Void
    private var sequence: UInt32 = 0, used = false
    init(owner: UUID = UUID(), exchange: @escaping Exchange, cancelled: @escaping () -> Bool,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, progress: @escaping (String,Int,Int) -> Void = { _,_,_ in }) {
        self.owner = owner; self.exchange = exchange; self.cancelled = cancelled; self.now = now; self.progress = progress
    }
    private func request(_ op: UInt8, _ body: [UInt8] = []) throws -> TimeStickRAMAuthPacket {
        guard sequence < UInt32.max else { throw TimeStickRAMAuthError("RAM authorization sequence exhausted.") }
        sequence += 1
        let packet = TimeStickRAMAuthPacket(operation: op, request: sequence, owner: owner, body: body)
        guard packet.wire() != nil else { throw TimeStickRAMAuthError("Invalid RAM authorization packet.") }; return packet
    }
    func authorize(_ package: TimeStickSignedRAMPackage, appVersion: String, expectedMAC: [UInt8]? = nil, expectedSerial: String? = nil) async throws -> TimeStickRAMAuthHandoff {
        guard !used else { throw TimeStickRAMAuthError("Start a fresh RAM authorization session.") }; used = true
        try package.requireAppVersion(appVersion)
        let authentication = package.manifestBytes + package.signature, start = now()
        var previous = start, claimed = false, handed = false, lease: UInt32 = 60000
        func active() throws {
            guard !cancelled(), !Task.isCancelled else { throw TimeStickRAMAuthError("RAM authorization was cancelled.") }
            let t = now()
            guard t.isFinite, start.isFinite, t >= previous, t-start < 55 else { throw TimeStickRAMAuthError("The RAM authorization window expired or its clock changed.") }; previous = t
        }
        func send(_ q: TimeStickRAMAuthPacket, retry: Bool = false, cleanup: Bool = false) async throws -> [UInt8] {
            if !cleanup { try active() }
            let r: TimeStickRAMAuthPacket
            do { r = try await exchange(q) }
            catch is TimeStickRAMAuthTimeout { guard retry else { throw TimeStickRAMAuthTimeout() }; try active(); r = try await exchange(q) }
            guard r.operation == q.operation, r.request == q.request, r.owner == q.owner else { throw TimeStickRAMAuthError("The RAM reply does not match this owner and request.") }
            if !cleanup && !handed { try active() }; return r.body
        }
        func checkLease(_ value: UInt32) throws {
            guard value > 0, value <= lease else { throw TimeStickRAMAuthError("The RAM authorization lease changed unexpectedly.") }; lease = value
        }
        func ack(_ b: [UInt8], length: Int = 12, phase: UInt8, received: Int) throws -> UInt32 {
            try TimeStickRAMAuthDevice.successful(b)
            guard b.count == length, b[2] == phase, b[3] == 0, TimeStickRAMAuthPacket.short(b,4) == received,
                  b[6] == 0, b[7] == 0, TimeStickRAMPacket.uint(b,8) <= 60000 else { throw TimeStickRAMAuthError("Unexpected RAM authorization acknowledgement.") }
            return TimeStickRAMPacket.uint(b,8)
        }
        do {
            try active(); progress("identifying",0,authentication.count)
            let device = try TimeStickRAMAuthDevice(await send(request(1)))
            try device.requireCompatible(package.manifest, expectedMAC: expectedMAC, expectedSerial: expectedSerial)
            guard device.phase == 0 else { throw TimeStickRAMAuthError("The RAM loader is already owned or unavailable.") }
            claimed = true
            let acquired = try TimeStickRAMAuthDevice(await send(request(2,TimeStickRAMAuthPacket.uuidBytes(package.manifest.packageId) + package.manifestHash),retry:true))
            try acquired.requireCompatible(package.manifest, expectedMAC: expectedMAC, expectedSerial: expectedSerial)
            guard acquired.phase == 1, acquired.sameIdentity(as:device) else { throw TimeStickRAMAuthError("The RAM device changed during authorization.") }
            try checkLease(acquired.remainingMilliseconds); progress("authorizing",0,authentication.count)
            let count = package.manifestBytes.count, begin = [UInt8(count & 255),UInt8(count >> 8),0x80,1]
            try checkLease(ack(await send(request(0x10,begin)),phase:2,received:0))
            for offset in stride(from:0,to:authentication.count,by:128) {
                let end = min(authentication.count,offset+128), chunk = [UInt8(offset & 255),UInt8(offset >> 8)] + Array(authentication[offset..<end])
                try checkLease(ack(await send(request(0x11,chunk),retry:true),phase:2,received:end)); progress("authorizing",end,authentication.count)
            }
            let ready = try await send(request(0x12)); try checkLease(ack(ready,length:66,phase:3,received:authentication.count))
            let image = try package.transferImage(mac:device.mac)
            guard Array(ready.dropFirst(12)) == image.manifest else { throw TimeStickRAMAuthError("The resident authorized a different RAM image.") }
            try active(); progress("handoff",authentication.count,authentication.count); handed = true
            try checkLease(ack(await send(request(0x13)),phase:4,received:authentication.count))
            return TimeStickRAMAuthHandoff(owner:owner,lastRequestID:sequence,deadline:start+55,image:image,remainingMilliseconds:lease)
        } catch {
            var confirmed = false
            if claimed && !handed && (error as? TimeStickRAMAuthError)?.status != 9,
               let reply = try? await send(request(0x14),cleanup:true), let remaining = try? ack(reply,phase:5,received:0) { confirmed = remaining == 0 }
            progress(handed ? "handoff-unconfirmed" : confirmed ? "cancelled" : "failed",0,authentication.count)
            if handed { throw TimeStickRAMAuthError("RAM handoff was submitted but its outcome is unconfirmed. It was not retried. Reconnect and identify Time Stick before continuing.") }
            throw error
        }
    }
}
