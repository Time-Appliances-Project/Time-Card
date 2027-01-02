import Foundation

// Development SysEx: noncommercial ID 0x7d, TSK v2, telemetry 0x10.
// All timestamps are device data. MIDI delivery time is never a PTP timestamp.
struct TimeStickMIDITelemetry {
    let bytes: [UInt8]
    static let length = 200
    static func decode(_ data: [UInt8]) -> TimeStickMIDITelemetry? {
        guard data.count == length, Array(data.prefix(7)) == [0xf0,0x7d,0x54,0x53,0x4b,2,0x10],
              data.last == 0xf7 else { return nil }
        var raw: [UInt8] = []
        for i in stride(from: 7, to: 199, by: 2) {
            guard data[i] < 128, data[i+1] < 2 else { return nil }
            raw.append(data[i] | (data[i+1] << 7))
        }
        var crc: UInt16 = 0xffff
        for b in raw.prefix(94) {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 { crc = (crc << 1) ^ (crc & 0x8000 != 0 ? 0x1021 : 0) }
        }
        guard crc == UInt16(raw[94]) | UInt16(raw[95]) << 8 else { return nil }
        return decodeRaw(Array(raw.prefix(94)))
    }
    /// Validates the public timing payload after its transport envelope has been checked.
    static func decodeRaw(_ raw: [UInt8]) -> TimeStickMIDITelemetry? {
        guard raw.count == 94,
              raw[10] & ~UInt8(31) == 0, raw[10] == 0 || raw[10] == 1 || raw[10] == 3 || raw[10] == 31,
              raw[4] & 1 == 0, raw[4..<10].contains(where: { $0 != 0 }) else { return nil }
        let row = TimeStickMIDITelemetry(bytes: Array(raw.prefix(94)))
        if row.flags & 1 != 0 && row.uint(22,4) >= 1_000_000_000 { return nil }
        if row.flags == 31 {
            guard [36,46,56,66].allSatisfy({row.uint($0,4)<1_000_000_000}),
                  row.signed(78,8) >= 0, abs(row.signed(86,4)) <= 100_000,
                  row.uint(90,4) > 0 else { return nil }
        } else if raw[26..<94].contains(where: {$0 != 0}) { return nil }
        return row
    }
    var flags: UInt8 { bytes[10] }
    var sequence: UInt32 { UInt32(uint(0,4)) }
    func uint(_ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | UInt64(bytes[offset+$1]) << (8*$1) }
    }
    func signed(_ offset: Int, _ count: Int) -> Int64 {
        let n = uint(offset,count)
        return count == 8 ? Int64(bitPattern:n) : Int64(Int32(bitPattern:UInt32(n)))
    }
    func stamp(_ offset: Int) -> [String: Any] {
        ["seconds":String(uint(offset,6)), "nanoseconds":Int(uint(offset+6,4))]
    }
    var dictionary: [String: Any] {
        var d: [String: Any] = ["sequence":sequence, "mac":bytes[4..<10].map {String(format:"%02x",$0)}.joined(separator:":"),
          "flags":Int(flags), "domain":Int(bytes[11]), "generation":uint(12,4),
          "kind":flags == 31 ? "exchange" : flags & 1 != 0 ? "clock" : "heartbeat",
          "hardwareTimestampClaims":flags == 31, "receivedAt":ISO8601DateFormatter().string(from:Date())]
        if flags & 1 != 0 { d["clock"] = stamp(16) }
        if flags == 31 {
            d["syncSequence"] = uint(26,2); d["delaySequence"] = uint(28,2)
            d["t1"] = stamp(30); d["t2"] = stamp(40); d["t3"] = stamp(50); d["t4"] = stamp(60)
            d["offsetNumerator"] = String(signed(70,8)); d["delayNumerator"] = String(signed(78,8))
            d["offsetNanoseconds"] = Double(signed(70,8))/131072
            d["meanPathDelayNanoseconds"] = Double(signed(78,8))/131072
            d["acknowledgedCorrectionPPB"] = signed(86,4); d["addend"] = uint(90,4)
        }
        return d
    }
}

struct TimeStickMIDIFramer {
    private var partial: [UInt8] = []
    mutating func feed(_ bytes: [UInt8]) -> [TimeStickMIDITelemetry] {
        var result: [TimeStickMIDITelemetry] = []
        for b in bytes {
            if b >= 0xf8 { continue }
            if b == 0xf0 { partial = [b]; continue }
            guard !partial.isEmpty else { continue }
            if partial.count >= TimeStickMIDITelemetry.length || (b >= 0x80 && b != 0xf7) {
                partial.removeAll(keepingCapacity:true); continue
            }
            partial.append(b)
            if b == 0xf7 {
                if let row = TimeStickMIDITelemetry.decode(partial) { result.append(row) }
                partial.removeAll(keepingCapacity:true)
            }
        }
        return result
    }
}

/// Independent hardware grandmaster snapshots. T1 and T4 need not belong to one exchange.
struct TimeStickMIDIGMTelemetry {
    let bytes: [UInt8]
    static func decode(_ wire: [UInt8]) -> Self? {
        guard wire.count == 200, Array(wire.prefix(7)) == [0xf0,0x7d,0x54,0x53,0x4b,3,0x22], wire.last == 0xf7 else { return nil }
        var raw: [UInt8] = []
        for at in stride(from:7,to:199,by:2) { guard wire[at]<128,wire[at+1]<2 else { return nil }; raw.append(wire[at]|wire[at+1]<<7) }
        guard TimeStickMIDIControl.crc(Array(raw.prefix(94))) == UInt16(raw[94])|UInt16(raw[95])<<8 else { return nil }
        return decodeRaw(Array(raw.prefix(94)))
    }
    static func decodeRaw(_ raw: [UInt8]) -> Self? {
        guard raw.count==94,raw[10]<=15,raw[4]&1==0,raw[4..<10].contains(where:{$0 != 0}),
              [0,1,2,9].contains(raw[74]),raw[75]==2,raw[82]<=1,raw[83]<=1,raw[84..<94].allSatisfy({$0==0}) else { return nil }
        let row=Self(bytes:raw)
        guard row.uint(80,2)<=60 else { return nil }
        for (flag,offset): (UInt8,Int) in [(1,16),(4,30),(8,40)] {
            if raw[10]&flag != 0 { guard row.uint(offset+6)<1_000_000_000 else { return nil } }
            else if raw[offset..<offset+10].contains(where:{$0 != 0}) { return nil }
        }
        if raw[10]&4==0 && row.uint(26,2) != 0 || raw[10]&8==0 && row.uint(28,2) != 0 { return nil }
        if raw[10]&12 != 0 && row.uint(12)==0 { return nil }
        if raw[10]&4 != 0 && row.uint(50)==0 || raw[10]&8 != 0 && row.uint(58)==0 { return nil }
        return row
    }
    var sequence: UInt32 { UInt32(uint(0)) }
    var mac: [UInt8] { Array(bytes[4..<10]) }
    func uint(_ offset: Int,_ count: Int=4) -> UInt64 { (0..<count).reduce(0) { $0|UInt64(bytes[offset+$1])<<(8*$1) } }
    func stamp(_ offset: Int) -> [String:Any] { ["seconds":String(uint(offset,6)),"nanoseconds":Int(uint(offset+6))] }
    var dictionary: [String:Any] {
        var row: [String:Any] = ["kind":"grandmaster","sequence":sequence,"mac":mac.map {String(format:"%02x",$0)}.joined(separator:":"),
            "flags":Int(bytes[10]),"domain":Int(bytes[11]),"generation":uint(12),"profile":"HardwareGM","hardwareTimestampClaims":bytes[10]&12 != 0,
            "syncTimestampCount":uint(50),"followUpDMACompletions":uint(54),"delayRequestTimestampCount":uint(58),"delayResponseDMACompletions":uint(62),
            "ignoredRequests":uint(66),"timestampErrors":uint(70),"phase":Int(bytes[74]),"error":uint(76),"remainingSeconds":uint(80,2),
            "nominalAndBuffersRestored":bytes[82]==1,"armed":bytes[83]==1,"receivedAt":ISO8601DateFormatter().string(from:Date()),
            "rawPayloadHex":bytes.map {String(format:"%02x",$0)}.joined()]
        if bytes[10]&1 != 0 { row["clock"]=stamp(16) }
        if bytes[10]&4 != 0 { row["syncSequence"]=uint(26,2);row["t1"]=stamp(30) }
        if bytes[10]&8 != 0 { row["delaySequence"]=uint(28,2);row["t4"]=stamp(40) }
        return row
    }
}
struct TimeStickMIDIGMFramer {
    private var partial: [UInt8] = []
    mutating func feed(_ chunk: [UInt8]) -> [TimeStickMIDIGMTelemetry] {
        var result: [TimeStickMIDIGMTelemetry] = []
        for byte in chunk {
            if byte>=0xf8 { continue }
            if byte==0xf0 { partial=[byte];continue }
            guard !partial.isEmpty else { continue }
            if partial.count>=200 || byte>=128 && byte != 0xf7 { partial=[];continue }
            partial.append(byte)
            if byte==0xf7 { if let row=TimeStickMIDIGMTelemetry.decode(partial) {result.append(row)};partial=[] }
        }
        return result
    }
}
