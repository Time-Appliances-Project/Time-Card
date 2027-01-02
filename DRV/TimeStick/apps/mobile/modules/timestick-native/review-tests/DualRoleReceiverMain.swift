import Foundation
import CoreMIDI

extension TimeStickMIDIReceiver {
    @MainActor static func reviewDualRole() async throws {
        let receiver=TimeStickMIDIReceiver();receiver.source=1;receiver.destination=1;receiver.epoch=1;receiver.commandNonce=100
        var awake = false
        receiver.runActivityChanged = { awake = $0 }
        receiver.deviceMAC=[0xcc,0x47,0x92,0,0x0d,0xd8];receiver.lastArrival=ProcessInfo.processInfo.systemUptime
        func wire(_ raw:[UInt8],version:UInt8=3,kind:UInt8=0x21)->[UInt8] {let crc=TimeStickMIDIControl.crc(raw);return [0xf0,0x7d,0x54,0x53,0x4b,version,kind]+(raw+[UInt8(truncatingIfNeeded:crc),UInt8(crc>>8)]).flatMap {[$0&127,$0>>7]}+[0xf7]}
        func deliver(_ frame:[UInt8]) {
            var packets=MIDIPacketList();withUnsafeMutablePointer(to:&packets) {pointer in
                let first=MIDIPacketListInit(pointer);_=MIDIPacketListAdd(pointer,MemoryLayout<MIDIPacketList>.size,first,0,frame.count,frame);receiver.receive(pointer,generation:1)
            }
        }
        var rate:UInt8=1,rateCapable=false,dropRate=false
        var role:UInt8=1,caps:UInt8=7,armed=false,generation:UInt8=0,sent:[[UInt8]]=[],dropStart=false
        receiver.transmit={_,_,request in
            let raw=stride(from:7,to:51,by:2).map {request[$0]|request[$0+1]<<7};sent.append(raw)
            let op=raw[8]
            if op==5 {if !rateCapable || dropRate {return noErr};if raw[12] != 0 {rate=raw[12]}}
            if op==2 { precondition(awake, "Screen must be protected before sending either role's Start") }
            if op==1 {precondition(raw[9]==1)}
            if op==2 {precondition(!armed);role=raw[9];generation+=1;armed=true;if dropStart {return noErr}}
            if op==3 {armed=false}
            if op==4 {precondition(raw[9]==role && raw[12]==generation && armed)}
            var ack=[UInt8](repeating:0,count:32);ack.replaceSubrange(0..<9,with:raw[0..<9]);ack[10]=armed ? 2:9;ack[11]=role
            ack[16]=generation;ack[20]=armed ? 14:0;ack.replaceSubrange(22..<28,with:receiver.deviceMAC!);ack[28]=42;ack[29]=caps;ack[30]=armed ? 0:1;ack[31]=armed ? 1:0
            if op==5 {ack[29]=63;ack[20]=rate}
            deliver(wire(ack));return noErr
        }
        _=try await receiver.command(operation:1)
        do {_=try receiver.selectRole("grandmaster");preconditionFailure("Fixed follower allowed role selection")} catch {}
        let legacyRate=try await receiver.rate(0)
        precondition(legacyRate["exchangeRateSupported"] as? Bool == false && legacyRate["exchangeRateHz"] == nil && sent.last?[8]==1)
        caps=31;rateCapable=true;receiver.lastArrival=ProcessInfo.processInfo.systemUptime
        _=try await receiver.command(operation:1)
        _=try await receiver.rate(0);precondition(receiver.exchangeRateHz==1)
        _=try await receiver.rate(2);precondition(receiver.exchangeRateHz==2 && receiver.control?.dictionary["remainingSeconds"] as? Int == 0)
        let rateSends=sent.count
        do {_=try await receiver.rate(3);preconditionFailure("Invalid rate allowed")} catch {}
        precondition(sent.count==rateSends)
        dropRate=true
        do {_=try await receiver.rate(4);preconditionFailure("Missing rate ACK accepted")} catch {}
        precondition(receiver.exchangeRateHz==nil)
        do {_=try await receiver.command(operation:2);preconditionFailure("Started after uncertain rate change")} catch {}
        dropRate=false;receiver.lastArrival=ProcessInfo.processInfo.systemUptime
        _=try await receiver.command(operation:1);_=try await receiver.rate(1);precondition(receiver.exchangeRateHz==1)
        let before=sent.count;_=try receiver.selectRole("grandmaster")
        precondition(!awake, "Read-only identification and role intent must not keep the screen awake")
        precondition(sent.count==before && receiver.deviceProfile==1 && receiver.selectedProfile==2)
        _=try await receiver.command(operation:2);await receiver.cancelRenewals()?.value
        precondition(awake)
        precondition(receiver.deviceProfile==2 && receiver.roleGeneration==1 && sent.last?[9]==2)
        do {_=try receiver.selectRole("follower");preconditionFailure("Running role changed")} catch {}
        let runningSends=sent.count
        do {_=try await receiver.rate(2);preconditionFailure("Running rate changed")} catch {}
        precondition(sent.count==runningSends)
        _=try await receiver.sendCommand(operation:4,extended:true,generation:1)
        var gm=[UInt8](repeating:0,count:94);gm[0]=1;gm.replaceSubrange(4..<10,with:receiver.deviceMAC!);gm[10]=15;gm[11]=42;gm[12]=1
        gm[26]=1;gm[28]=2;gm[50]=1;gm[58]=1;gm[74]=2;gm[75]=2;gm[80]=14;gm[83]=1
        deliver(wire(gm,kind:0x22));precondition(receiver.gmJournal.total==1)
        _=try await receiver.command(operation:3)
        precondition(!awake)
        _=try receiver.selectRole("follower");_=try await receiver.command(operation:2);await receiver.cancelRenewals()?.value
        precondition(awake)
        precondition(receiver.deviceProfile==1 && receiver.roleGeneration==2 && sent.last?[9]==1)
        gm[0]=2;gm[28]=3;deliver(wire(gm,kind:0x22));precondition(receiver.gmJournal.total==1)
        var follower=[UInt8](repeating:0,count:94);follower[0]=3;follower.replaceSubrange(4..<10,with:receiver.deviceMAC!)
        follower[10]=31;follower[11]=42;follower[12]=1;follower[26]=1;follower[28]=4;follower[90]=1
        deliver(wire(follower,version:2,kind:0x10));precondition(receiver.journal.uniqueCount==0)
        follower[12]=2;deliver(wire(follower,version:2,kind:0x10));precondition(receiver.journal.uniqueCount==1)
        _=try await receiver.sendCommand(operation:4,extended:true,generation:2)
        receiver.noteBackgroundInterruption()
        precondition(receiver.snapshot()["interruptionReason"] as? String != nil)
        _=try await receiver.command(operation:3)
        precondition(!awake)
        let file=try receiver.exportRun(),report=try JSONSerialization.jsonObject(with:Data((file["json"] as! String).utf8)) as! [String:Any]
        precondition(report["firmwareRole"] as? String=="DualRole")
        precondition(report["interruptionReason"] as? String != nil)
        precondition((report["samples"] as? [[String:Any]])?.count==1 && (report["grandmasterRecords"] as? [[String:Any]])?.count==1)
        let saved=try receiver.savedRuns();precondition(saved.contains {$0["firmwareRole"] as? String=="DualRole" && $0["sampleCount"] as? Int==2})
        // A lost Start ACK leaves local ownership uncertain. Stop using the old role still
        // accepts the dual firmware's actual-role cleanup ACK and never starts again.
        // Archive inspection can exceed the status freshness window. Simulate
        // the next telemetry frame and obtain a fresh reply before this case.
        follower[0] &+= 1;deliver(wire(follower,version:2,kind:0x10))
        _=try await receiver.command(operation:1)
        _=try receiver.selectRole("grandmaster");dropStart=true
        do {_=try await receiver.sendCommand(operation:2,extended:true,waitTicks:2);preconditionFailure("Lost ACK returned success")} catch {}
        precondition(receiver.deviceProfile==1 && armed && role==2 && receiver.mayOwnActiveRun)
        precondition(awake && receiver.snapshot()["interruptionReason"] == nil, "Uncertain Start retains activity and clears an older interruption")
        _=try await receiver.command(operation:3)
        precondition(!awake)
        precondition(!armed && !receiver.mayOwnActiveRun && receiver.deviceProfile==2 && receiver.roleGeneration==3)
        let count=sent.count;receiver.controlArrival=ProcessInfo.processInfo.systemUptime-3
        do {_=try receiver.selectRole("follower");preconditionFailure("Stale role selection accepted")} catch {}
        precondition(sent.count==count)
        await receiver.closeSession();precondition(Self.processClient==0)
        precondition(!awake)
        print("Dual-role receiver: capability-gated idle intent, no implicit send, GM/follower Start and renewal profiles, stale-role/generation filtering, mixed archive and lost-Start Stop recovery passed without hardware.")
    }
}
