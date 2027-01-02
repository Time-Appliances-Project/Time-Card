import Foundation

struct TimeStickMIDIControl {
    let bytes: [UInt8]
    static func crc(_ bytes: [UInt8]) -> UInt16 {
        var value: UInt16 = 0xffff
        for byte in bytes {
            value ^= UInt16(byte) << 8
            for _ in 0..<8 { value = (value << 1) ^ (value & 0x8000 != 0 ? 0x1021 : 0) }
        }
        return value
    }
    static func command(nonce: UInt32, sequence: UInt32, operation: UInt8, duration: UInt16, mac: [UInt8], extended: Bool = false, generation: UInt32 = 0, profile: UInt8 = 1, correction: Int32 = 0, sampleToken: UInt32 = 0) -> [UInt8]? {
        guard let raw = rawCommand(nonce: nonce, sequence: sequence, operation: operation, duration: duration,
                                   mac: mac, extended: extended, generation: generation, profile: profile, correction: correction, sampleToken: sampleToken) else { return nil }
        let checksum = crc(raw)
        return [0xf0,0x7d,0x54,0x53,0x4b,3,0x20] +
            (raw + [UInt8(truncatingIfNeeded: checksum), UInt8(checksum >> 8)]).flatMap { [$0 & 127, $0 >> 7] } + [0xf7]
    }
    /// Transport-independent command payload. Each transport supplies its own envelope and integrity check.
    static func rawCommand(nonce: UInt32, sequence: UInt32, operation: UInt8, duration: UInt16, mac: [UInt8], extended: Bool = false, generation: UInt32 = 0, profile: UInt8 = 1, correction: Int32 = 0, sampleToken: UInt32 = 0) -> [UInt8]? {
        guard nonce != 0, sequence != 0, (1...11).contains(operation), mac.count == 6, [1,2,3,4].contains(profile) else { return nil }
        switch operation {
        case 1: guard duration == 0, generation == 0 else { return nil }
        case 2: guard generation == 0, extended ? duration == 15 : (5...60).contains(duration) else { return nil }
        case 3: guard duration == 0, !extended, generation == 0 else { return nil }
        case 4: guard duration == 0, extended, generation != 0 else { return nil }
        case 5: guard [0,1,2,4].contains(duration), !extended, generation == 0 else { return nil }
        case 11: guard duration <= 256, !extended, generation == 0 else { return nil }
        case 6: guard duration == 0, !extended, generation == 0 else { return nil }
        case 7: guard profile == 3, duration == 0, !extended, generation != 0, abs(Int64(correction)) <= 100_000 else { return nil }
        case 8: guard duration == 0, generation == 0, !extended else { return nil }
        case 9: guard profile == 4, generation == 0, !extended, abs(Int64(correction)) <= 100_000 else { return nil }
        case 10: guard profile == 4, !extended, abs(Int64(correction)) < 1_000_000_000 else { return nil }
        default: return nil
        }
        var raw = [UInt8](repeating: 0, count: [7,9,10].contains(operation) ? 30 : 22)
        for i in 0..<4 { raw[i] = UInt8(truncatingIfNeeded: nonce >> (8*i)); raw[4+i] = UInt8(truncatingIfNeeded: sequence >> (8*i)) }
        raw[8] = operation; raw[9] = profile; raw[10] = 42; raw[11] = extended ? 1 : 0
        let value = [7,9,10].contains(operation) ? UInt32(bitPattern:correction) : operation == 4 ? generation : UInt32(duration)
        for i in 0..<4 { raw[12+i] = UInt8(truncatingIfNeeded: value >> (8*i)) }
        raw.replaceSubrange(16..<22, with: mac)
        if [7,9,10].contains(operation) {for i in 0..<4 {raw[22+i]=UInt8(truncatingIfNeeded:generation>>(8*i));raw[26+i]=UInt8(truncatingIfNeeded:sampleToken>>(8*i))}}
        return raw
    }
    static func decode(_ data: [UInt8]) -> TimeStickMIDIControl? {
        guard [76,100].contains(data.count), Array(data.prefix(7)) == [0xf0,0x7d,0x54,0x53,0x4b,3,0x21], data.last == 0xf7 else { return nil }
        var raw: [UInt8] = []
        for i in stride(from: 7, to: data.count-1, by: 2) {
            guard data[i] < 128, data[i+1] < 2 else { return nil }
            raw.append(data[i] | data[i+1] << 7)
        }
        let count=raw.count-2
        guard crc(Array(raw.prefix(count))) == UInt16(raw[count]) | UInt16(raw[count+1]) << 8 else { return nil }
        return decodeRaw(Array(raw.prefix(count)))
    }
    static func decodeRaw(_ raw: [UInt8]) -> TimeStickMIDIControl? {
        guard [32,44].contains(raw.count),(raw.count==44)==(raw[8]==7),
              (1...11).contains(raw[8]),raw[9]<=5,[0,1,2,9].contains(raw[10]),[1,2,3,4].contains(raw[11]),
              raw[30]<=1,raw[31]<=1,raw[22]&1==0,raw[22..<28].contains(where:{$0 != 0}) else {return nil}
        switch raw[8] {
        case 11: guard raw[29]==159 else {return nil}
        case 5: guard raw[29]==63,raw[21]==0,[1,2,4].contains(raw[20]) else {return nil}
        case 6,7: guard raw[29]==95 else {return nil}
        case 9,10: guard raw[29]==127, raw[11]==4 else {return nil}
        default:
            guard raw[11]==1 ? [3,7,31].contains(raw[29]) : raw[11]==2 ? [15,31].contains(raw[29]) : raw[29]==31 else {return nil}
            guard raw[8] != 4 || raw[29]&4 != 0 else {return nil}
        }
        let value=TimeStickMIDIControl(bytes:raw)
        if raw[8]==7,raw[9]==0,raw[31]==1 {
            let ppb=Int32(bitPattern:value.uint(32))
            guard raw[11]==3,abs(Int64(ppb))<=100_000,
                  value.uint(36)==UInt32(Int64(0x80000000)+Int64(0x80000000)*Int64(ppb)/1_000_000_000),value.uint(40)<=2_000_000_000 else {return nil}
        }
        return value
    }
    func uint(_ offset: Int, _ count: Int = 4) -> UInt32 {
        (0..<count).reduce(0) { $0 | UInt32(bytes[offset+$1]) << (8*$1) }
    }
    var nonce: UInt32 { uint(0) }
    var sequence: UInt32 { uint(4) }
    var operation: UInt8 { bytes[8] }
    var result: UInt8 { bytes[9] }
    var mac: [UInt8] { Array(bytes[22..<28]) }
    var profile: UInt8 { bytes[11] }
    var continuousSupported: Bool { bytes[29] & 4 != 0 }
    var dualRoleSupported: Bool { bytes[29] & 31 == 31 }
    var dictionary: [String: Any] {
        var value: [String:Any] = ["sequence": sequence, "operation": Int(operation), "result": Int(result), "phase": Int(bytes[10]),
         "error": uint(12), "generation": uint(16), "remainingSeconds": operation == 5 ? 0 : Int(uint(20,2)),
         "exchangeRateSupported": operation == 5, "exchangeRateHz": operation == 5 ? Int(uint(20,2)) : 0,
         "nominalAndBuffersRestored": bytes[30] == 1, "armed": bytes[31] == 1,
         "profile": profile == 4 ? "HostClock" : profile == 2 ? "HardwareGM" : profile == 3 ? "AppServo" : "PI", "hardwareGrandmasterSupported":bytes[29]&8 != 0, "dualRoleSupported":dualRoleSupported,
         "supportedRoles":dualRoleSupported ? ["follower","grandmaster"] : [profile==2 ? "grandmaster":"follower"], "domain": Int(bytes[28]), "domainSupported": operation == 11, "maximumDurationSeconds": 60,
         "continuousSupported": continuousSupported, "leaseSeconds": continuousSupported ? 15 : 60]
        if operation==6 {value["appServoSupported"]=bytes[29]&64 != 0}
        if operation==7 && result==0 && bytes[31]==1 && uint(12)==0 {value["acknowledgedCorrectionPPB"]=Int32(bitPattern:uint(32));value["addend"]=uint(36);value["applicationDelayNs"]=uint(40)}
        return value
    }
}
struct TimeStickMIDIControlFramer {
    private var partial: [UInt8] = []
    mutating func feed(_ data: [UInt8]) -> [TimeStickMIDIControl] {
        var result: [TimeStickMIDIControl] = []
        for byte in data {
            if byte >= 0xf8 { continue }
            if byte == 0xf0 { partial = [byte]; continue }
            guard !partial.isEmpty else { continue }
            if partial.count >= 100 || (byte >= 128 && byte != 0xf7) { partial.removeAll(keepingCapacity: true); continue }
            partial.append(byte)
            if byte == 0xf7 {
                if let ack = TimeStickMIDIControl.decode(partial) { result.append(ack) }
                partial.removeAll(keepingCapacity: true)
            }
        }
        return result
    }
}
