import Foundation
import CoreMIDI

extension TimeStickMIDIReceiver {
    @MainActor static func reviewGrandmaster() async throws {
        let fixture=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))) as! [String:Any]
        func hex(_ text:String)->[UInt8] {stride(from:0,to:text.count,by:2).map {at in let start=text.index(text.startIndex,offsetBy:at);return UInt8(text[start..<text.index(start,offsetBy:2)],radix:16)!}}
        let golden=hex(fixture["sysexHex"] as! String),raw=hex(fixture["rawHex"] as! String)
        func wire(_ bytes:[UInt8],kind:UInt8=0x22)->[UInt8] {let crc=TimeStickMIDIControl.crc(bytes);return [0xf0,0x7d,0x54,0x53,0x4b,3,kind]+(bytes+[UInt8(truncatingIfNeeded:crc),UInt8(crc>>8)]).flatMap {[$0&127,$0>>7]}+[0xf7]}
        let row=TimeStickMIDIGMTelemetry.decode(golden)!
        precondition(row.bytes==raw && row.uint(26,2)==1 && row.uint(28,2)==16384)
        precondition(row.uint(36)==1_000_000 && row.uint(46)==1_500_000)
        precondition(row.dictionary["t2"]==nil && row.dictionary["offsetNanoseconds"]==nil)
        precondition(TimeStickMIDITelemetry.decode(golden)==nil)
        for split in 0...golden.count {
            var framer=TimeStickMIDIGMFramer()
            precondition((framer.feed(Array(golden.prefix(split)))+framer.feed(Array(golden.dropFirst(split)))).count==1)
        }
        for at in 7..<199 {var corrupt=golden;corrupt[at]^=1;precondition(TimeStickMIDIGMTelemetry.decode(corrupt)==nil)}
        var alternateDomain=raw;alternateDomain[11]=1
        precondition(TimeStickMIDIGMTelemetry.decode(wire(alternateDomain))?.bytes[11]==1)
        for (at,value):(Int,UInt8) in [(10,16),(74,3),(75,1),(82,2),(83,2),(84,1)] {
            var invalid=raw;invalid[at]=value;precondition(TimeStickMIDIGMTelemetry.decode(wire(invalid))==nil)
        }
        for (flag,sequence,stamp):(UInt8,Int,Int) in [(4,26,30),(8,28,40)] {
            var independent=raw;independent[10] &= ~flag
            independent.replaceSubrange(sequence..<sequence+2,with:[UInt8](repeating:0,count:2))
            independent.replaceSubrange(stamp..<stamp+10,with:[UInt8](repeating:0,count:10))
            precondition(TimeStickMIDIGMTelemetry.decodeRaw(independent) != nil)
            independent[stamp]=1;precondition(TimeStickMIDIGMTelemetry.decodeRaw(independent)==nil)
        }
        var journal=TimeStickMIDIGMJournal();journal.receive(row,at:1)
        var repeated=raw;repeated[0]=2;repeated[16]=101
        journal.receive(TimeStickMIDIGMTelemetry.decodeRaw(repeated)!,at:2)
        precondition(journal.total==1 && journal.repeats==1)
        repeated[28]=1;repeated[40]=101;journal.receive(TimeStickMIDIGMTelemetry.decodeRaw(repeated)!,at:3)
        precondition(journal.total==2 && journal.snapshots(limit:10).count==2)
        // Exercise the actual 12,000-snapshot ring. Every independent T4 change survives until the bounded retention limit.
        for i in 0..<12000 {
            repeated[28]=UInt8(truncatingIfNeeded:i);repeated[29]=UInt8(truncatingIfNeeded:i>>8)
            journal.receive(TimeStickMIDIGMTelemetry.decodeRaw(repeated)!,at:Double(i+4))
        }
        precondition(journal.total==12002 && journal.dropped==2 && journal.snapshots(limit:13000).count==12000)

        let receiver=TimeStickMIDIReceiver();receiver.source=1;receiver.destination=1;receiver.epoch=1;receiver.commandNonce=123
        func deliver(_ frame:[UInt8]) {
            var packets=MIDIPacketList()
            withUnsafeMutablePointer(to:&packets) {pointer in
                let first=MIDIPacketListInit(pointer)
                _=MIDIPacketListAdd(pointer,MemoryLayout<MIDIPacketList>.size,first,0,frame.count,frame)
                receiver.receive(pointer,generation:1)
            }
        }
        var idle=raw;idle[10]=0;idle.replaceSubrange(12..<74,with:[UInt8](repeating:0,count:62));idle[74]=0;idle[80]=0;idle[82]=1;idle[83]=0
        deliver(wire(idle));precondition(receiver.deviceMAC==row.mac && receiver.deviceProfile==nil && receiver.total==1)
        do {_=try await receiver.command(operation:2);preconditionFailure("Unidentified GM Start accepted")} catch {}
        var sent:[[UInt8]]=[],armed=false,generation:UInt32=0,lastACK:[UInt8]=[]
        receiver.transmit={_,_,request in
            let bytes=stride(from:7,to:51,by:2).map {request[$0]|request[$0+1]<<7};sent.append(bytes)
            let op=bytes[8];precondition(bytes[9]==(op==1 ? 1:2))
            if op==2 {armed=true;generation+=1;precondition(bytes[11]==1 && bytes[12]==15)}
            if op==3 {armed=false}
            if op==4 {precondition(armed && bytes[12]==UInt8(generation) && bytes[11]==1)}
            var ack=[UInt8](repeating:0,count:32);ack.replaceSubrange(0..<9,with:bytes[0..<9]);ack[10]=armed ? 2:9;ack[11]=2
            ack[16]=UInt8(generation);ack[20]=armed ? 14:0;ack.replaceSubrange(22..<28,with:row.mac)
            ack[28]=42;ack[29]=15;ack[30]=armed ? 0:1;ack[31]=armed ? 1:0;lastACK=ack;deliver(wire(ack,kind:0x21));return noErr
        }
        let identified=try await receiver.command(operation:1)
        precondition(identified["profile"] as? String=="HardwareGM" && receiver.continuousNegotiated && !armed)
        precondition(sent.map{$0[8]}==[1,1])
        do {_=try receiver.selectRole("follower");preconditionFailure("Fixed GM firmware allowed role selection")} catch {}
        precondition(sent.map{$0[8]}==[1,1])
        // A matched nonce/sequence from a different firmware role cannot replace the negotiated role.
        var foreign=lastACK;foreign[11]=1;foreign[29]=7;deliver(wire(foreign,kind:0x21));precondition(receiver.control?.profile==2)
        _=try await receiver.command(operation:2);await receiver.cancelRenewals()?.value
        precondition(armed && receiver.continuousRun && receiver.renewalGeneration==1)
        _=try await receiver.sendCommand(operation:4,extended:true,generation:1)
        var measurement=raw;measurement[0]=2;deliver(wire(measurement))
        measurement[0]=3;measurement[28]=1;measurement[40]=101;deliver(wire(measurement))
        precondition(receiver.gmJournal.total==2 && receiver.journal.uniqueCount==0 && receiver.received.isEmpty)
        let snapshot=receiver.snapshot();precondition((snapshot["grandmaster"] as? [String:Any])?["uniqueSnapshots"] as? Int==2)
        _=try await receiver.command(operation:3);precondition(!armed && !receiver.mayOwnActiveRun)
        let exported=try receiver.exportRun(),report=try JSONSerialization.jsonObject(with:Data((exported["json"] as! String).utf8)) as! [String:Any]
        precondition(report["firmwareRole"] as? String=="HardwareGM" && report["uniqueExchanges"] as? Int==0)
        precondition((report["grandmasterRecords"] as? [[String:Any]])?.count==2)
        precondition((report["lastDeviceControlStatus"] as? [String:Any])?["profile"] as? String=="HardwareGM")
        let saved=try receiver.savedRuns();precondition(saved.contains {$0["firmwareRole"] as? String=="HardwareGM" && $0["sampleCount"] as? Int==2})
        var forged=report,records=report["grandmasterRecords"] as! [[String:Any]];records[0]["syncTimestampCount"]=99;forged["grandmasterRecords"]=records
        do {_=try receiver.runStore.save(JSONSerialization.data(withJSONObject:forged));preconditionFailure("A changed counter disagreed with raw bytes but was archived")} catch {}
        // Export trimming must be counted separately from the 12,000-row live ring.
        receiver.gmJournal=journal;receiver.dualRoleNegotiated=true
        for i in 0..<6002 {
            var follower=[UInt8](repeating:0,count:94);follower.replaceSubrange(4..<10,with:row.mac)
            follower[10]=31;follower[11]=42;follower[12]=1
            follower[28]=UInt8(truncatingIfNeeded:i);follower[29]=UInt8(truncatingIfNeeded:i>>8)
            receiver.journal.receive(TimeStickMIDITelemetry(bytes:follower),at:Double(i+1))
        }
        let trimmedFile=try receiver.exportRun()
        let trimmed=try JSONSerialization.jsonObject(with:Data((trimmedFile["json"] as! String).utf8)) as! [String:Any]
        precondition((trimmed["grandmasterRecords"] as? [[String:Any]])?.count==6000)
        precondition((trimmed["grandmaster"] as? [String:Any])?["droppedSnapshots"] as? Int==6002)
        precondition((trimmed["samples"] as? [[String:Any]])?.count==6000 && trimmed["droppedExchanges"] as? Int==2)
        precondition(receiver.gmJournal.dropped==2 && receiver.journal.dropped==0, "Export must not mutate live retention counters")
        await receiver.closeSession();precondition(receiver.source==0 && Self.processClient==0)
        print("Hardware GM: firmware golden frame, independent T1/T4, strict role negotiation, Start/renew/Stop profile2, bounded raw journal and archive without follower samples passed without hardware access.")
    }
}
