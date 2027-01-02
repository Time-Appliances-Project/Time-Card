import Foundation
import CoreFoundation

enum TimeStickGNSSOptions {
    // Expo dictionary values can be Double even when JavaScript supplied a
    // whole number. Reject fractions and booleans instead of truncating them.
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }
}

/// Shared I/O protocol. Serial and PPS observations do not establish clock traceability.
struct TimeStickGNSSPacket {
    var version: UInt8 = 5
    let kind: UInt8
    let raw: [UInt8]
    static let baudRates: [UInt32] = [9600,19200,38400,57600,115200]
    func uint(_ offset:Int,_ count:Int=4)->UInt32 { (0..<count).reduce(0){$0|UInt32(raw[offset+$1])<<(8*$1)} }
    var mac: [UInt8] {
        let at = kind==0x41 ? 32 : kind==0x43 ? 76 : 10
        return Array(raw[at..<at+6])
    }
    var generation: UInt32 { uint(kind==0x41 ? 28 : kind==0x43 ? 24 : 0) }
    var sequence: UInt32 { uint(4) }
    var result: UInt8 { raw[9] }
    var ioActive: Bool { kind==0x41 && (raw[10]==1 || raw[10]==3 || (version==6 && (raw[48] != 0 || uint(42,2)>0))) }
    var ioFault: Bool { kind==0x41 && (raw[10]==2 || (version==6 && raw[68] != 0)) }
    func matchesPPS(_ value: UInt32) -> Bool {
        guard kind == 0x41, version == 6, !ioFault, UInt32(raw[48]) == (value & 3) else { return false }
        // The device retains the previous route and polarity when PPS is off.
        return raw[48] == 0 || (UInt32(raw[49]) == ((value >> 2) & 1) && UInt32(raw[50]) == ((value >> 3) & 1))
    }
    static func command(nonce:UInt32,sequence:UInt32,operation:UInt8,value:UInt32,mac:[UInt8],version:UInt8=5,tx:[UInt8]=[],headerOutputAcknowledged:Bool=false)->[UInt8]? {
        guard nonce != 0,sequence != 0,[5,6].contains(version),(1...(version==6 ? 9:4)).contains(operation),
              mac.count==6,mac[0]&1==0,mac.contains(where:{$0 != 0}) else { return nil }
        switch operation {
        case 2,6: guard baudRates.contains(value) else {return nil}
        case 4: guard value != 0 else {return nil}
        case 5: guard value & ~15==0,value&3 != 3 else {return nil}
        default: guard value==0 else {return nil}
        }
        guard operation==7 ? (1...4).contains(tx.count) : tx.isEmpty,
              operation==6 ? headerOutputAcknowledged : !headerOutputAcknowledged else {return nil}
        var raw=[UInt8](repeating:0,count:22)
        for i in 0..<4 { raw[i]=UInt8(truncatingIfNeeded:nonce>>(8*i));raw[4+i]=UInt8(truncatingIfNeeded:sequence>>(8*i));raw[12+i]=UInt8(truncatingIfNeeded:value>>(8*i)) }
        raw[8]=operation;raw[9]=1;raw[10]=UInt8(tx.count);raw[11]=headerOutputAcknowledged ? 1:0
        for (i,b) in tx.enumerated(){raw[12+i]=b}
        raw.replaceSubrange(16..<22,with:mac)
        let crc=TimeStickMIDIControl.crc(raw)
        return [0xf0,0x7d,0x54,0x53,0x4b,version,0x40]+(raw+[UInt8(truncatingIfNeeded:crc),UInt8(crc>>8)]).flatMap {[$0&127,$0>>7]}+[0xf7]
    }
    static func decode(_ wire:[UInt8])->TimeStickGNSSPacket? {
        guard wire.count>=8,Array(wire.prefix(5))==[0xf0,0x7d,0x54,0x53,0x4b],[5,6].contains(wire[5]),wire.last==0xf7 else { return nil }
        let version=wire[5],kind=wire[6],length=kind==0x41 ? (version==6 ? 80:48):kind==0x42 ? 64:kind==0x43 && version==6 ? 84:kind==0x44 && version==6 ? 88:0
        guard length>0,wire.count==8+(length+2)*2 else { return nil }
        var raw:[UInt8]=[]
        for i in stride(from:7,to:wire.count-1,by:2) { guard wire[i]<128,wire[i+1]<2 else { return nil };raw.append(wire[i]|wire[i+1]<<7) }
        guard TimeStickMIDIControl.crc(Array(raw.prefix(length)))==UInt16(raw[length])|UInt16(raw[length+1])<<8 else { return nil }
        let packet=TimeStickGNSSPacket(version:version,kind:kind,raw:Array(raw.prefix(length)))
        guard packet.mac[0]&1==0,packet.mac.contains(where:{$0 != 0}) else { return nil }
        if kind==0x41 {
            guard packet.uint(0) != 0,packet.sequence != 0,(1...(version==6 ? 9:4)).contains(raw[8]),raw[9]<=5,raw[10]<=(version==6 ? 3:2),raw[11]<=1,
                  raw[26]==0,raw[27]==0,raw[40]==1,raw[41]&0xf0==0,packet.uint(42,2)<=15,
                  raw[44..<48].allSatisfy({$0==0}), packet.uint(12)==0 || baudRates.contains(packet.uint(12)) else { return nil }
            if raw[11]==0 {guard raw[9]==2,raw[10]==0,raw[41]==0,packet.uint(42,2)==0 else {return nil}}
            if raw[10]==1 {
                guard raw[11]==1,raw[41]&7==7,packet.generation != 0,baudRates.contains(packet.uint(12)),packet.uint(38,2)>0 else { return nil }
            } else if raw[41]&1 != 0 { return nil }
            if version==6 {
                guard raw[48]<=2,raw[49]<=1,raw[50]<=1,raw[51]<=1,raw[68]<=1,raw[69]==0,raw[76]<=4,raw[77]==7,raw[78] & ~31==0,raw[79]==0,
                      packet.uint(56)<1_000_000_000,raw[51]==0 || (raw[48] != 0 && packet.uint(70,2)<=2500 && packet.uint(52)>0),
                      raw[10] != 3 || (raw[11]==1 && raw[41]&7==0 && packet.generation != 0 && baudRates.contains(packet.uint(12)) && packet.uint(38,2)>0) else {return nil}
            }
        } else if kind==0x42 {
            guard packet.generation != 0,packet.sequence != 0,(1...42).contains(raw[8]),raw[9]&0xfc==0,
                  raw[(20+Int(raw[8]))..<64].allSatisfy({$0==0}),
                  UInt64(packet.uint(16))+UInt64(raw[8])<=UInt64(UInt32.max) else { return nil }
        } else if kind==0x44 {
            guard packet.uint(0) != 0,packet.sequence != 0,raw[8]==9,raw[9]==0,
                  packet.uint(16)<=7,packet.uint(20) & ~15==0 else { return nil }
        } else {
            guard packet.uint(0) != 0,packet.sequence != 0,raw[8]==8,raw[9]==0,raw[10]==0,raw[11]==0,
                  Array(raw[12..<16])==Array("UPT1".utf8),packet.uint(16)==1|(72<<16),packet.uint(20) & ~255==0,raw[82]==0,raw[83]==0 else {return nil}
            let flags=packet.uint(20)
            guard flags&8==0 || flags&7==7 else {return nil}
        }
        return packet
    }
}
struct TimeStickGNSSFramer {
    private var partial:[UInt8]=[]
    mutating func feed(_ bytes:[UInt8])->[TimeStickGNSSPacket] {
        var packets:[TimeStickGNSSPacket]=[]
        for byte in bytes {
            if byte>=0xf8 { continue }
            if byte==0xf0 { partial=[byte];continue }
            guard !partial.isEmpty else { continue }
            if partial.count>=188 || (byte>=128 && byte != 0xf7) { partial.removeAll(keepingCapacity:true);continue }
            partial.append(byte)
            if byte==0xf7 { if let packet=TimeStickGNSSPacket.decode(partial){packets.append(packet)};partial.removeAll(keepingCapacity:true) }
        }
        return packets
    }
}

/// Accessed under the shared receiver lock. Only bounded raw RX chunks are retained.
struct TimeStickGNSSState {
    private(set) var availability="unknown"
    private(set) var status:TimeStickGNSSPacket?
    private(set) var statusArrival:TimeInterval?
    private var lastRX:TimeInterval?
    private var ptm:TimeStickGNSSPacket?
    private var ptmArrival:TimeInterval?
    mutating func receivePTM(_ packet:TimeStickGNSSPacket,at now:TimeInterval){ptm=packet;ptmArrival=now}
    private var ppsInputID: String?
    private var ppsInputConnector = "ufl"
    private var ppsInputPolarity: UInt8 = 0
    private var ppsInputSamples: [[String: Any]] = []
    private var ppsInputLastPulse: UInt32 = 0
    private var sessionID=UUID().uuidString
    private var chunks:[[String:Any]]=[]
    private var chunkSizes:[Int]=[]
    private var byteCount=0,ordinal=0,clientDropped=0
    private var lastSequence:UInt32?
    private var nextOffset:UInt32=0
    private var observedReceived:UInt32=0
    private var observedLoss:UInt64=0
    private var discontinuity=false,saturated=false
    mutating func unsupported(){if availability=="unknown" {availability="unsupported"}}
    mutating func receiveStatus(_ packet:TimeStickGNSSPacket,at now:TimeInterval){
        if packet.generation != status?.generation && !(status?.raw[10]==1 && packet.raw[10]==1 && packet.raw[8] != 2) {
            sessionID=UUID().uuidString;chunks=[];chunkSizes=[];byteCount=0;ordinal=0;clientDropped=0
            lastSequence=nil;nextOffset=0;observedReceived=0;observedLoss=0;lastRX=nil;discontinuity=false;saturated=false
        }
        if packet.raw[11]==0 && packet.result==2 {availability="unsupported"}
        else if packet.raw[11]==1 {availability="available"}
        if packet.version == 6, packet.result == 0, packet.raw[48] == 1, !packet.ioFault {
            let pulse = packet.uint(52)
            if ppsInputID == nil || status?.version != 6 || status?.raw[48] != 1 ||
                (packet.raw[8] == 5 && status?.sequence != packet.sequence) || pulse < ppsInputLastPulse {
                ppsInputID = UUID().uuidString
                ppsInputConnector = packet.raw[49] == 1 ? "ufl" : "gnss-header"
                ppsInputPolarity = packet.raw[50]
                ppsInputSamples = []
                ppsInputLastPulse = 0
            }
            if packet.raw[51] == 1, pulse > ppsInputLastPulse, packet.uint(56) < 1_000_000_000 {
                let seconds = UInt64(packet.uint(60)) | (UInt64(packet.uint(64) & 65535) << 32)
                ppsInputSamples.append(["pulse": pulse, "seconds": String(seconds), "nanoseconds": packet.uint(56)])
                ppsInputLastPulse = pulse
                if ppsInputSamples.count > 120 { ppsInputSamples.removeFirst() }
            }
        }
        status=packet;statusArrival=now
        observedReceived=max(observedReceived,packet.uint(16));saturated = saturated || packet.raw[41]&8 != 0
    }
    mutating func receiveData(_ packet:TimeStickGNSSPacket,at now:TimeInterval){
        guard availability=="available",let status,status.raw[10]==1,packet.version==status.version,
              packet.generation==status.generation,packet.mac==status.mac,
              lastSequence == nil || packet.sequence>lastSequence! else { return }
        let count=Int(packet.raw[8]),offset=packet.uint(16)
        guard offset>=nextOffset else { return }
        let gap=UInt64(offset-nextOffset)
        let lost=packet.raw[9]&1 != 0 || gap>0 || (lastSequence != nil && packet.sequence != lastSequence!+1)
        discontinuity = discontinuity || lost;saturated = saturated || packet.raw[9]&2 != 0
        observedLoss+=gap;nextOffset=offset+UInt32(count);observedReceived=max(observedReceived,nextOffset)
        lastSequence=packet.sequence;lastRX=now;ordinal+=1
        let bytes=Array(packet.raw[20..<(20+count)])
        chunks.append(["sequence":ordinal,"deviceSequence":packet.sequence,"bytesBase64":Data(bytes).base64EncodedString(),
                       "receivedMonotonicMilliseconds":now*1000,"discontinuity":lost])
        chunkSizes.append(count);byteCount+=count
        while chunks.count>256 || byteCount>16384 {
            chunks.removeFirst();let removed=chunkSizes.removeFirst();byteCount-=removed;clientDropped+=removed
        }
    }
    func snapshot(now:TimeInterval,mayOwnRX:Bool,error:String?)->[String:Any]{
        var value:[String:Any]=["availability":availability,"active":status?.raw[10]==1,
            "supportedBaudRates":availability=="available" ? TimeStickGNSSPacket.baudRates:[],
            "rxBytes":observedReceived,"droppedBytes":max(observedLoss,UInt64(status?.uint(20) ?? 0)),
            "clientDroppedBytes":clientDropped,"overflow":discontinuity || (status?.uint(20) ?? 0)>0,
            "sessionID":sessionID,"chunks":chunks,"mayOwnRX":mayOwnRX]
        if let error { value["error"]=error }
        if let ppsInputID, let status {
            let mac = status.mac.map { String(format: "%02x", $0) }.joined(separator: ":")
            value["ppsHistory"] = ["id": ppsInputID, "mac": mac, "connector": ppsInputConnector,
                "polarity": ppsInputPolarity, "samples": ppsInputSamples]
        }
        if let ptm,let ptmArrival {
            let flags=ptm.uint(20),age=max(0,now-ptmArrival)
            value["ptm"]=["ageSeconds":age,"superSpeed":flags&1 != 0,"usbActive":flags&2 != 0,"enabled":flags&4 != 0,
                "linkDelayValid":flags&8 != 0,"captureEnabled":flags&16 != 0,"autoUpdate":flags&32 != 0,
                "counterStable":flags&64 != 0,"measurementOnly":flags&128 != 0,"generation":ptm.uint(24),
                "successfulMeasurements":ptm.uint(28),"failedMeasurements":ptm.uint(32),"rawLinkDelay":ptm.uint(40),
                "rawPHCWords":[ptm.uint(60),ptm.uint(64),ptm.uint(68)],"crossTimestampQualified":false]
        }
        if let status {
            value["ioProtocolVersion"]=status.version;value["mayOwnIO"]=mayOwnRX
            value["serialMode"]=status.raw[10]==1 ? "rx":status.raw[10]==3 ? "tx":status.raw[10]==2 ? "fault":"off"
            value["leaseSeconds"]=max(0,Double(status.uint(42,2))-max(0,now-(statusArrival ?? now)))
            if status.version==6 {
                value["sharedControls"]=status.raw[11]==1 && status.raw[78]&31==31
                value["txAcceptedTotal"]=status.uint(72);value["lastTXAccepted"]=status.raw[76]
                let age=Double(status.uint(70,2))/1000+max(0,now-(statusArrival ?? now))
                value["pps"]=["mode":status.raw[48]==1 ? "input":status.raw[48]==2 ? "output":"off",
                    "connector":status.raw[49]==1 ? "ufl":"gnss-header","polarity":status.raw[50],
                    "captureFresh":status.raw[48]==1 && status.raw[51]==1 && age<=2.5 && !status.ioFault,
                    "captureAgeSeconds":age,"observedCaptures":status.uint(52),
                    "seconds":String(UInt64(status.uint(60))|(UInt64(status.uint(64)&65535)<<32)),
                    "nanoseconds":status.uint(56),"fault":status.ioFault]
            }
            value["generation"]=status.generation;value["mac"]=status.mac.map{String(format:"%02x",$0)}.joined(separator:":")
            value["counterSaturated"]=saturated
            if status.uint(12)>0 {value["baudRate"]=status.uint(12);value["framing"]="8N1"}
        }
        if let statusArrival {value["statusAgeSeconds"]=max(0,now-statusArrival)}
        if let lastRX {value["lastRXAgeSeconds"]=max(0,now-lastRX)}
        return value
    }
}
