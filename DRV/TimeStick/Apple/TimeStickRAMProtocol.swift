import Foundation
import CryptoKit

struct TimeStickRAMError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// RAM-only TVR1 messages. This is a different protocol from persistent TUP1 updates.
struct TimeStickRAMPacket: Equatable {
    static let prefix: [UInt8] = [0xf0,0x7d,0x54,0x53,0x4b,5,0x40]
    static let maximumWire = 400
    let operation: UInt8
    let request: UInt32
    let owner: UUID
    let body: [UInt8]
    static func crc(_ bytes: [UInt8]) -> UInt32 {
        var value: UInt32 = 0xffffffff
        for byte in bytes {
            value ^= UInt32(byte)
            for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 1 ? 0xedb88320 : 0) }
        }
        return value ^ 0xffffffff
    }
    static func little(_ n: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> ($0*8)) } }
    static func uint(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[at+$1]) << ($1*8) }
    }
    func raw(response: Bool = false) -> [UInt8]? {
        guard (1...7).contains(operation), request != 0, body.count <= 160 else { return nil }
        var uuid = owner.uuid
        var value: [UInt8] = [0x54,0x56,0x52,0x31,operation,response ? 1 : 0,UInt8(body.count),0]
        value += Self.little(request)
        value += withUnsafeBytes(of: &uuid) { Array($0) }
        value += [0,0,0,0] + body
        return value + Self.little(Self.crc(value))
    }
    func wire(response: Bool = false) -> [UInt8]? {
        guard let raw = raw(response: response) else { return nil }
        return Self.prefix + raw.flatMap { [$0 & 127,$0 >> 7] } + [0xf7]
    }
    static func decode(_ wire: [UInt8], response: Bool = true) -> Self? {
        guard wire.count >= 80, wire.count <= maximumWire, wire.count % 2 == 0,
              Array(wire.prefix(7)) == prefix, wire.last == 0xf7 else { return nil }
        var raw: [UInt8] = []
        for i in stride(from:7,to:wire.count-1,by:2) {
            guard wire[i] < 128, wire[i+1] < 2 else { return nil }
            raw.append(wire[i] | wire[i+1] << 7)
        }
        guard Array(raw.prefix(4)) == [0x54,0x56,0x52,0x31], (1...7).contains(raw[4]),
              raw[5] == (response ? 1 : 0), raw[7] == 0, raw[6] <= 160,
              raw[28..<32].allSatisfy({ $0 == 0 }), raw.count == 36+Int(raw[6]),
              uint(raw,8) != 0, crc(Array(raw.dropLast(4))) == uint(raw,raw.count-4) else { return nil }
        let b = Array(raw[12..<28])
        return Self(operation:raw[4],request:uint(raw,8),owner:UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])),body:Array(raw[32..<raw.count-4]))
    }
}
struct TimeStickRAMFramer {
    private var bytes: [UInt8] = []
    mutating func feed(_ chunk: [UInt8]) -> [TimeStickRAMPacket] {
        var packets: [TimeStickRAMPacket] = []
        for byte in chunk {
            if byte >= 0xf8 { continue }
            if byte == 0xf0 { bytes=[byte]; continue }
            guard !bytes.isEmpty else { continue }
            if bytes.count >= TimeStickRAMPacket.maximumWire || (byte >= 128 && byte != 0xf7) { bytes=[]; continue }
            bytes.append(byte)
            if bytes.count <= 7 && bytes != Array(TimeStickRAMPacket.prefix.prefix(bytes.count)) { bytes=[]; continue }
            if byte == 0xf7 {
                if let packet=TimeStickRAMPacket.decode(bytes) { packets.append(packet) }
                bytes=[]
            }
        }
        return packets
    }
}

/// Board-pinned development payload. The bootstrap must independently pin the same digest.
/// This cannot be used as a persistent update or as a general signed catalog package.
struct TimeStickRAMImage {
    let manifest: [UInt8]
    let payload: [UInt8]
    let mac: String
    let version: String
    let sha256: String
    struct File: Decodable {
        let format: String
        let manifestBase64: String
        let payloadBase64: String
    }
    init(json: String) throws {
        guard json.utf8.count <= 110_000,
              let file=try? JSONDecoder().decode(File.self,from:Data(json.utf8)),
              file.format == "timestick-pinned-ram-v1",
              let m=Data(base64Encoded:file.manifestBase64), m.count == 54,
              m.base64EncodedString() == file.manifestBase64,
              let p=Data(base64Encoded:file.payloadBase64), p.count <= 0x12000,
              p.base64EncodedString() == file.payloadBase64 else {
            throw TimeStickRAMError("Select a valid Time Stick RAM firmware package.")
        }
        let bytes=Array(m), code=TimeStickRAMPacket.uint(bytes,6), data=TimeStickRAMPacket.uint(bytes,10), bss=TimeStickRAMPacket.uint(bytes,14)
        guard bytes[0]&1 == 0, bytes.prefix(6).contains(where:{$0 != 0}),
              code >= 132, code <= 0x11000, code%4 == 0, data > 0, data <= 0x1000, data%4 == 0,
              bss >= data, bss <= 0x3400, p.count == Int(code+data),
              Array(p[Int(code)..<Int(code)+4]) == Array(bytes[18..<22]),
              Array(SHA256.hash(data:p)) == Array(bytes[22..<54]) else {
            throw TimeStickRAMError("Firmware version, memory layout or SHA-256 verification failed.")
        }
        manifest=bytes;payload=Array(p)
        mac=bytes.prefix(6).map{String(format:"%02x",$0)}.joined(separator:":")
        version=bytes[18..<22].map{String(format:"%02x",$0)}.joined()
        sha256=bytes[22..<54].map{String(format:"%02x",$0)}.joined()
    }
    var summary: [String:Any] { ["mac":mac,"version":version,"sha256":sha256,"bytes":payload.count,"storage":"ram"] }
}

@MainActor final class TimeStickRAMSession {
    typealias Exchange = (TimeStickRAMPacket) async throws -> TimeStickRAMPacket
    private let exchange: Exchange
    private let cancelled: () -> Bool
    private let now: () -> TimeInterval
    private let progress: (String,Int,Int) -> Void
    private let owner: UUID
    private let deadline: TimeInterval?
    private var sequence: UInt32
    private var began=false, activationSubmitted=false
    init(owner: UUID = UUID(), initialSequence: UInt32 = 0, deadline: TimeInterval? = nil,
         exchange: @escaping Exchange, cancelled: @escaping () -> Bool,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         progress: @escaping (String,Int,Int) -> Void) {
        self.owner=owner;self.sequence=initialSequence;self.deadline=deadline
        // A resident authorization handoff binds ownership before TVR1 INFO/BEGIN.
        self.began=initialSequence>0
        self.exchange=exchange;self.cancelled=cancelled;self.now=now;self.progress=progress
    }
    private func packet(_ op: UInt8,_ body: [UInt8]=[]) throws -> TimeStickRAMPacket {
        guard sequence < UInt32.max else { throw TimeStickRAMError("Firmware request sequence exhausted.") }
        sequence+=1;return TimeStickRAMPacket(operation:op,request:sequence,owner:owner,body:body)
    }
    private func send(_ q: TimeStickRAMPacket) async throws -> TimeStickRAMPacket {
        let r=try await exchange(q)
        guard r.operation==q.operation, r.request==q.request, r.owner==q.owner,
              r.body.count == (q.operation == 1 ? 64 : 6), r.body[0] == 0 else {
            throw TimeStickRAMError("The Time Stick did not acknowledge this firmware request.")
        }
        return r
    }
    func load(_ image: TimeStickRAMImage) async throws -> [String:Any] {
        let start=now(), total=image.payload.count
        var previous=start, completed=0
        func active() throws {
            guard !cancelled(), !Task.isCancelled else { throw TimeStickRAMError("Firmware loading was cancelled.") }
            let instant=now()
            guard instant.isFinite, start.isFinite, instant >= previous, instant-start < 55,
                  deadline == nil || (deadline!.isFinite && instant < deadline!) else { throw TimeStickRAMError("The firmware loading window expired. Reconnect Time Stick before retrying.") }
            previous=instant
        }
        do {
            try active();progress("identifying",0,total)
            let info=try await send(packet(1))
            guard info.body[1]==0, TimeStickRAMPacket.uint(info.body,2)==0,
                  Array(info.body[6..<10]) == [1,0,128,0], Array(info.body[10..<64])==image.manifest else {
                throw TimeStickRAMError("This bootstrap does not admit the selected firmware for this Time Stick.")
            }
            try active();began=true
            let begin=try await send(packet(2,image.manifest))
            guard begin.body[1]==1, TimeStickRAMPacket.uint(begin.body,2)==0 else { throw TimeStickRAMError("RAM transfer did not start in the expected state.") }
            var offset=0
            while offset < total {
                try active()
                let end=min(offset+128,total), q=try packet(3,TimeStickRAMPacket.little(UInt32(offset))+Array(image.payload[offset..<end]))
                // Retry only an exact chunk, which firmware treats as idempotent.
                let r: TimeStickRAMPacket
                do { r=try await send(q) }
                catch { try active();r=try await send(q) }
                guard r.body[1]==1, TimeStickRAMPacket.uint(r.body,2)==UInt32(end) else { throw TimeStickRAMError("The device committed an unexpected RAM offset.") }
                offset=end;completed=end;progress("transferring",offset,total)
            }
            try active();progress("verifying",total,total)
            let verified=try await send(packet(4))
            guard verified.body[1]==2, TimeStickRAMPacket.uint(verified.body,2)==UInt32(total) else { throw TimeStickRAMError("The device did not verify the complete RAM image.") }
            try active();progress("activating",total,total);activationSubmitted=true
            let activated=try await send(packet(5))
            guard activated.body[1]==3, TimeStickRAMPacket.uint(activated.body,2)==UInt32(total) else { throw TimeStickRAMError("Firmware activation could not be confirmed.") }
            progress("awaiting-reconnection",total,total)
            return image.summary.merging(["activationAcknowledged":true,"bootVerified":false]) { _,new in new }
        } catch {
            var confirmed=false
            if began && !activationSubmitted, let q=try? packet(6), let r=try? await send(q) { confirmed = r.body[1]==4 }
            progress(activationSubmitted ? "activation-unconfirmed" : confirmed ? "cancelled" : "failed",completed,total)
            if activationSubmitted { throw TimeStickRAMError("Activation was submitted, but its result is unconfirmed. Reconnect and identify Time Stick before continuing. It was not retried.") }
            throw error
        }
    }
}
