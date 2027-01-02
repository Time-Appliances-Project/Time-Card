import Foundation
import CoreMIDI
extension TimeStickMIDIReceiver {
    @MainActor static func reviewAppServo() async throws {
        let receiver=TimeStickMIDIReceiver()
        receiver.source=1;receiver.destination=1;receiver.epoch=1;receiver.commandNonce=321
        receiver.deviceMAC=[0xcc,0x47,0x92,0,0x0f,0x37];receiver.lastArrival=ProcessInfo.processInfo.systemUptime
        func put(_ raw: inout [UInt8],_ at:Int,_ value:UInt64,_ count:Int=4) {for i in 0..<count {raw[at+i]=UInt8(truncatingIfNeeded:value>>(i*8))}}
        func wire(_ raw:[UInt8],version:UInt8=3,kind:UInt8=0x21) -> [UInt8] {
            let crc=TimeStickMIDIControl.crc(raw)
            return [0xf0,0x7d,0x54,0x53,0x4b,version,kind]+(raw+[UInt8(truncatingIfNeeded:crc),UInt8(crc>>8)]).flatMap {[$0&127,$0>>7]}+[0xf7]
        }
        func deliver(_ wire:[UInt8]) {
            var packets=MIDIPacketList();withUnsafeMutablePointer(to:&packets) {pointer in
                let first=MIDIPacketListInit(pointer);_=MIDIPacketListAdd(pointer,MemoryLayout<MIDIPacketList>.size,first,0,wire.count,wire);receiver.receive(pointer,generation:1)
            }
        }
        var capable=false,armed=false,role:UInt8=1,generation:UInt32=0,corrections=0,stale=false,badReadback=false,dropCorrection=false
        var lastRequest:[UInt8]=[],commands:[UInt8]=[]
        receiver.transmit={_,_,request in
            let length=request.count==72 ? 30:22
            let raw=stride(from:7,to:7+length*2,by:2).map {request[$0]|request[$0+1]<<7}
            lastRequest=raw;commands.append(raw[8])
            let op=raw[8]
            if op==6 && !capable {return noErr}
            if op==2 {armed=true;role=raw[9];generation+=1}
            if op==3 {armed=false}
            if op==7 {corrections+=1;if dropCorrection {return noErr}}
            var ack=[UInt8](repeating:0,count:op==7 ? 44:32)
            ack.replaceSubrange(0..<9,with:raw[0..<9]);ack[10]=armed ? 2:9;ack[11]=role;put(&ack,16,UInt64(generation))
            ack[20]=armed ? 14:0;ack.replaceSubrange(22..<28,with:receiver.deviceMAC!);ack[28]=42;ack[29]=op>=6 ? 95:31;ack[30]=armed ? 0:1;ack[31]=armed ? 1:0
            if op==7 {
                let ppb=Int32(bitPattern:raw[12..<16].enumerated().reduce(UInt32(0)) {$0|UInt32($1.element)<<($1.offset*8)})
                precondition(role==3 && raw[22]==UInt8(generation) && abs(Int(ppb))<=10000)
                ack[9]=stale ? 4:0;put(&ack,32,UInt64(UInt32(bitPattern:ppb)))
                put(&ack,36,UInt64(TimeStickAppServo.addend(ppb))+(badReadback ? 1:0));put(&ack,40,10_000_000)
            }
            deliver(wire(ack));return noErr
        }
        func sample(_ sequence:UInt32,_ offset:Int64=100) {
            var raw=[UInt8](repeating:0,count:94);put(&raw,0,UInt64(sequence));raw.replaceSubrange(4..<10,with:receiver.deviceMAC!)
            raw[10]=31;raw[11]=42;put(&raw,12,UInt64(generation));put(&raw,26,UInt64(sequence),2);put(&raw,28,UInt64(sequence+100),2)
            for at in [30,40,50,60] {put(&raw,at,100+UInt64(sequence),6)}
            put(&raw,70,UInt64(bitPattern:offset*131072),8);put(&raw,78,1000*131072,8);put(&raw,90,0x80000000)
            deliver(wire(raw,version:2,kind:0x10))
        }
        func waitFor(_ condition:() -> Bool) async {
            for _ in 0..<200 {if condition() {return};try? await Task.sleep(nanoseconds:10_000_000)}
            preconditionFailure("App servo transition timed out")
        }
        _=try await receiver.command(operation:1)
        _=try await receiver.configureAppServo([:]);precondition(receiver.appServoSupported==false && commands.last==1)
        // Explicit reconnection clears cached capability knowledge. Simulate that here.
        receiver.appServoSupported=nil;capable=true;receiver.lastArrival=ProcessInfo.processInfo.systemUptime
        var config=TimeStickAppServoConfig();config.kind = .kalman;config.lockSamples=1
        _=try await receiver.configureAppServo(config.dictionary);precondition(receiver.appServoSupported==true && receiver.appServoConfig.kind == .kalman)
        _=try await receiver.command(operation:2)
        precondition(role==3 && receiver.deviceProfile==3 && receiver.appServoTask != nil)
        do {_=try await receiver.configureAppServo(config.dictionary);preconditionFailure("Changed active servo settings")} catch {}
        sample(1);await waitFor {receiver.appServoEvents.count==1}
        precondition(receiver.appServoEvents[0]["generation"] as? UInt32==1)
        precondition(receiver.appServoRuns[0]["firstLockSeconds"] as? Double==0)
        precondition(receiver.controlEvents.allSatisfy {$0["operation"] as? Int != 7})
        let count=corrections;sample(1);try await Task.sleep(nanoseconds:100_000_000);precondition(corrections==count)
        stale=true;sample(2);await waitFor {corrections>count};try await Task.sleep(nanoseconds:80_000_000)
        precondition(receiver.appServoEvents.count==1 && receiver.mayOwnActiveRun)
        stale=false;sample(3);await waitFor {receiver.appServoEvents.count==2}
        _=try await receiver.command(operation:3);precondition(!armed && receiver.appServoTask==nil)
        let stopped=corrections;sample(4);try await Task.sleep(nanoseconds:80_000_000);precondition(corrections==stopped)
        let report=try JSONSerialization.jsonObject(with:Data((try receiver.exportRun()["json"] as! String).utf8)) as! [String:Any]
        precondition((report["appServoRuns"] as? [[String:Any]])?.count==1 && (report["appServoEvents"] as? [[String:Any]])?.count==2)
        precondition((report["appServoRuns"] as? [[String:Any]])?.first?["firstLockSeconds"] as? Double==0)
        // Bad hardware readback is never committed and automatically requests Stop.
        receiver.lastArrival=ProcessInfo.processInfo.systemUptime;_=try await receiver.command(operation:2)
        badReadback=true;sample(5);await waitFor {!armed}
        precondition(receiver.appServoStatus["state"] as? String=="failed" && receiver.appServoEvents.count==2)
        badReadback=false;_=try await receiver.command(operation:3)
        // Stop between packet delivery and the native ACK wait must retain the accepted correction.
        receiver.lastArrival=ProcessInfo.processInfo.systemUptime;_=try await receiver.command(operation:2)
        let beforeCancel=corrections;sample(6);await waitFor {corrections>beforeCancel}
        _=try await receiver.command(operation:3)
        precondition(receiver.appServoEvents.count==3 && receiver.appServoStatus["state"] as? String=="stopped")
        // Closing during an outstanding adjustment waits for it, then stops and prevents restart.
        receiver.lastArrival=ProcessInfo.processInfo.systemUptime;_=try await receiver.command(operation:2)
        dropCorrection=true;sample(7);await waitFor {lastRequest[8]==7}
        await receiver.closeSession();precondition(!armed && receiver.source==0 && receiver.appServoTask==nil)
        let afterClose=corrections;try await Task.sleep(nanoseconds:100_000_000);precondition(corrections==afterClose)
        print("App servo receiver: capability fallback, native configuration, profile3, sample-bound correction, duplicate/stale handling, readback fault Stop, report provenance and close during correction passed without hardware.")
    }
}
