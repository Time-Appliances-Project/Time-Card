// The runner appends this extension to the unmodified receiver source so it can
// inspect private state. All filesystem writes use an isolated temporary home.
import Foundation
import CoreMIDI

extension TimeStickMIDIReceiver {
    @MainActor static func reviewLifecycle() async throws {
        func check(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            let result = try condition(); precondition(result, "Lifecycle check failed", line: line)
        }
        @MainActor func waitFor(_ condition: () -> Bool) async {
            for _ in 0..<2000 {
                if condition() { return }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
            preconditionFailure("Lifecycle test did not reach its expected state")
        }
        var bytes = [UInt8](repeating: 0, count: 94)
        bytes[4] = 0xcc; bytes[5] = 0x47; bytes[6] = 0x92; bytes[8] = 0x0f; bytes[9] = 0x52
        bytes[10] = 31; bytes[11] = 42; bytes[12] = 1
        let measurement = TimeStickMIDITelemetry(bytes: bytes)
        var previous = TimeStickMIDIJournal()
        previous.receive(measurement, at: 100)
        let oldData = try JSONSerialization.data(withJSONObject: previous.report(frames: 1, connected: false, source: "TimeStick", now: 101))
        let documents = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("TimeCardStudio/TimeStick/Reports")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try oldData.write(to: documents.appendingPathComponent("timestick-midi-last-run.json"))

        let receiver = TimeStickMIDIReceiver()
        // A device cannot enable persistent writes merely by reporting capability flags.
        let unqualified = TimeStickMIDIReceiver()
        unqualified.source=1;unqualified.destination=2;unqualified.epoch=1
        unqualified.firmwareDeviceInfo=["recoveryImageSHA256":String(repeating:"11",count:32),
            "recoveryProtocol":"tstk-ab-v1","inactiveSlotStaging":true,"atomicActivation":true,
            "protectedRecovery":true,"trialBootRollback":true,"timingIdle":true,"cleanupConfirmed":true]
        unqualified.firmwareInfoArrival=ProcessInfo.processInfo.systemUptime
        var firmwareSends=0
        unqualified.transmit={_,_,_ in firmwareSends+=1;return noErr}
        for op in 0x10...0x18 {
            do { _=try await unqualified.firmwareExchange(operation:op,requestID:1,transfer:UUID().uuidString,bodyBase64:"")
                preconditionFailure("Unqualified persistent firmware command was accepted") } catch {}
        }
        precondition(firmwareSends==0 && !unqualified.commandBusy)
        // A supported protocol can explicitly deny updates after a volatile RAM boot.
        // Keep that distinct from corrupt replies and clear any earlier admission cache.
        let discovery=TimeStickMIDIReceiver()
        discovery.source=1;discovery.destination=2;discovery.epoch=1
        discovery.deviceMAC=[0xcc,0x47,0x92,0,0x0f,0x37]
        var unsupported=[UInt8](repeating:0,count:278)
        unsupported[0]=2;unsupported[2]=2
        unsupported.replaceSubrange(32..<38,with:discovery.deviceMAC!)
        discovery.transmit={_,_,_ in
            discovery.firmwareReply=TimeStickFirmwarePacket(operation:1,requestID:1,
                transferID:discovery.firmwareTransferID!,body:unsupported)
            return noErr
        }
        discovery.firmwareDeviceInfo=unqualified.firmwareDeviceInfo
        discovery.firmwareInfoArrival=ProcessInfo.processInfo.systemUptime
        let denied=try await discovery.firmwareInfo()
        precondition(denied["status"] as? String=="unavailable" && denied["device"]==nil)
        precondition(discovery.firmwareDeviceInfo==nil && discovery.firmwareInfoArrival==nil && !discovery.commandBusy)
        unsupported[0]=3
        do { _=try await discovery.firmwareInfo();preconditionFailure("Busy device granted firmware admission") }
        catch { precondition(String(describing:error).contains("cleanup")) }
        precondition(discovery.firmwareDeviceInfo==nil && discovery.firmwareInfoArrival==nil && !discovery.commandBusy)
        unsupported[0]=2
        for index in [32,4] {
            let original=unsupported[index];unsupported[index]=index==32 ? 0xce:16
            do { _=try await discovery.firmwareInfo();preconditionFailure("Invalid denial accepted") } catch {}
            precondition(!discovery.commandBusy && discovery.firmwareDeviceInfo==nil)
            unsupported[index]=original
        }
        for op in 0x10...0x18 {
            do { _=try await discovery.firmwareExchange(operation:op,requestID:1,transfer:UUID().uuidString,bodyBase64:"")
                preconditionFailure("Unsupported image admitted persistent mutation") } catch {}
        }
        // The serial reader waits for migration queued by init.
        try check(try receiver.savedRuns().count == 1)
        try check((try receiver.savedRun(id: previous.id)["json"] as! String).data(using: .utf8) == oldData)
        receiver.total = 1 // A new connection has only a heartbeat, no completed exchange.
        try check(try receiver.savedRuns().count == 1)
        try check((try receiver.savedRun(id: previous.id)["json"] as! String).data(using: .utf8) == oldData)
        receiver.journal.receive(measurement, at: 200)
        try check(try receiver.savedRuns().count == 2)

        receiver.epoch = 1; receiver.source = 1
        receiver.commandNonce = 7; receiver.commandSequence = 2; receiver.commandOperation = 2
        receiver.deviceMAC = [0xcc, 0x47, 0x92, 0, 0x0f, 0x52]
        receiver.mayOwnActiveRun = true
        func feed(operation: UInt8, sequence: UInt32, armed: Bool, nonce: UInt8 = 7, callbackEpoch: UInt64 = 1,
                  result: UInt8 = 0, firmwareError: UInt32 = 0, remaining: UInt16 = 0) {
            var raw = [UInt8](repeating: 0, count: 32)
            raw[0] = nonce; raw.replaceSubrange(4..<8,with:TimeStickRAMPacket.little(sequence))
            raw[8] = operation; raw[9] = result; raw[10] = armed ? 2 : 9; raw[11] = 1
            raw.replaceSubrange(12..<16,with:TimeStickRAMPacket.little(firmwareError))
            raw[20]=UInt8(truncatingIfNeeded:remaining);raw[21]=UInt8(remaining>>8)
            raw.replaceSubrange(22..<28, with: receiver.deviceMAC!)
            raw[28] = 42; raw[29] = 3; raw[30] = armed ? 0 : 1; raw[31] = armed ? 1 : 0
            let crc = TimeStickMIDIControl.crc(raw)
            let frame: [UInt8] = [0xf0, 0x7d, 0x54, 0x53, 0x4b, 3, 0x21] +
                (raw + [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]).flatMap { [$0 & 127, $0 >> 7] } + [0xf7]
            var list = MIDIPacketList()
            withUnsafeMutablePointer(to: &list) { pointer in
                let first = MIDIPacketListInit(pointer)
                _ = MIDIPacketListAdd(pointer, MemoryLayout<MIDIPacketList>.size, first, 0, frame.count, frame)
                receiver.receive(pointer, generation: callbackEpoch)
            }
        }
        feed(operation: 1, sequence: 2, armed: false)
        precondition(receiver.control == nil && receiver.mayOwnActiveRun)
        feed(operation: 2, sequence: 2, armed: true)
        precondition(receiver.control?.operation == 2 && receiver.mayOwnActiveRun)
        let startEvents=receiver.controlEvents.count
        feed(operation:2,sequence:2,armed:true,remaining:14)
        feed(operation:2,sequence:2,armed:true,remaining:13)
        precondition(receiver.controlEvents.count==startEvents)
        precondition(receiver.controlEvents.last?["repeatedAcknowledgments"] as? Int == 2)
        precondition(receiver.controlEvents.last?["lastRemainingSeconds"] as? Int == 13)
        receiver.commandSequence = 3; receiver.commandOperation = 3
        feed(operation: 3, sequence: 3, armed: false, nonce: 8)
        precondition(receiver.control?.sequence == 2 && receiver.mayOwnActiveRun)
        feed(operation: 3, sequence: 3, armed: false, callbackEpoch: 0)
        precondition(receiver.control?.sequence == 2 && receiver.mayOwnActiveRun)
        feed(operation: 3, sequence: 2, armed: false)
        precondition(receiver.control?.sequence == 2 && receiver.mayOwnActiveRun)
        feed(operation: 3, sequence: 3, armed: false)
        precondition(receiver.control?.sequence == 3 && !receiver.mayOwnActiveRun)

        // A periodic error ACK must not fill the bounded journal and discard the
        // accepted Start or first failure. New command sequences remain distinct.
        receiver.commandSequence=4
        feed(operation:3,sequence:4,armed:false,result:5,firmwareError:92)
        let transitions=receiver.controlEvents.count
        for _ in 0..<1000 { feed(operation:3,sequence:4,armed:false,result:5,firmwareError:92) }
        precondition(receiver.controlEvents.count==transitions)
        precondition(receiver.controlEvents.last?["repeatedAcknowledgments"] as? Int == 1000)
        precondition(receiver.control?.sequence==4 && receiver.control?.uint(12)==92)
        for sequence in UInt32(5)..<305 {
            receiver.commandSequence=sequence
            feed(operation:3,sequence:sequence,armed:false,result:5,firmwareError:92)
        }
        precondition(receiver.controlEvents.count==240 && receiver.controlEventsDropped>0)
        precondition(receiver.controlEvents.contains { $0["sequence"] as? UInt32 == 2 && $0["firstAcceptedStart"] as? Bool == true })
        precondition(receiver.controlEvents.contains { $0["sequence"] as? UInt32 == 4 && $0["firstControlFailure"] as? Bool == true })
        precondition(receiver.controlEvents.last?["sequence"] as? UInt32 == 304)

        // Lost telemetry prevents Stop submission. Closing must retain uncertainty.
        var awake = false
        receiver.runActivityChanged = { awake = $0 }
        receiver.mayOwnActiveRun = true; receiver.control = nil; receiver.lastArrival = nil
        receiver.refreshRunActivity(); precondition(awake)
        await receiver.closeSession()
        precondition(!awake, "Disconnect releases display activity even when hardware cleanup is uncertain")
        precondition(receiver.source == 0 && receiver.mayOwnActiveRun && receiver.shutdownError != nil)
        let last = try JSONSerialization.jsonObject(with: Data((try receiver.exportRun()["json"] as! String).utf8)) as! [String: Any]
        precondition(last["shutdownError"] != nil)
        try check(try receiver.savedRuns().count == 2)

        // Physical removal retires only that connection. The live UI can load
        // a replacement, while the archived run still records unknown cleanup.
        receiver.observedSource = 77
        receiver.connectionRemoved(endpoint: 78)
        precondition(receiver.mayOwnActiveRun && receiver.shutdownError != nil)
        let detachedEpoch = receiver.epoch
        receiver.connectionRemoved(endpoint: 77)
        precondition(receiver.epoch > detachedEpoch && receiver.source == 0 && receiver.observedSource == 0)
        precondition(!receiver.mayOwnActiveRun && !receiver.mayOwnGNSS && receiver.shutdownError == nil)
        precondition(receiver.snapshot()["connected"] as? Bool == false)
        precondition(receiver.snapshot()["commandsSupported"] as? Bool == false)
        precondition(receiver.snapshot()["interruptionReason"] != nil)
        // Later checkpoints must not overwrite the original failure with a
        // fabricated clean shutdown merely because host ownership was released.
        receiver.checkpointAt = 0
        _ = receiver.snapshot()
        let detached = try JSONSerialization.jsonObject(with: Data((try receiver.exportRun()["json"] as! String).utf8)) as! [String: Any]
        precondition(detached["shutdownError"] != nil)
        receiver.observedSource = 88; receiver.source = 88; receiver.mayOwnActiveRun = true
        let replacementEpoch = receiver.epoch
        receiver.connectionRemoved(endpoint: 77)
        precondition(receiver.source == 88 && receiver.mayOwnActiveRun && receiver.epoch == replacementEpoch)
        receiver.observedObjects=[88,188,288];receiver.observedSince=100
        receiver.objectRemoved(88,receivedAt:99)
        receiver.objectRemoved(999,receivedAt:101)
        precondition(receiver.source==88 && receiver.epoch==replacementEpoch)
        receiver.objectRemoved(288,receivedAt:101) // Parent device removal also retires the endpoint.
        precondition(receiver.source==0 && receiver.epoch>replacementEpoch && receiver.observedObjects.isEmpty)
        receiver.source = 0; receiver.observedSource = 0; receiver.mayOwnActiveRun = false

        let ioDetached = TimeStickMIDIReceiver()
        ioDetached.source=91;ioDetached.observedSource=91;ioDetached.mayOwnGNSS=true
        ioDetached.connectionRemoved(endpoint:91)
        precondition(!ioDetached.mayOwnGNSS && ioDetached.shutdownError==nil)
        precondition(ioDetached.detachedShutdownError?.contains("PPS/serial")==true)

        let pending = TimeStickMIDIReceiver()
        pending.commandBusy = true // Hold the existing close while a new connect is queued.
        let connection = Task { @MainActor in try await pending.connect(id: 123) }
        await waitFor { pending.connecting }
        do {
            try await pending.connect(id: 456)
            preconditionFailure("Overlapping connect must be rejected")
        } catch {
            precondition(error.localizedDescription.contains("already in progress"))
        }
        let before = pending.connectionIntent
        let closing = Task { @MainActor in await pending.closeSession() }
        await waitFor { pending.connectionIntent != before }
        pending.commandBusy = false
        switch await connection.result {
        case .success: preconditionFailure("Closed workspace must cancel pending connect")
        case .failure(let error): precondition(error.localizedDescription.contains("cancelled"))
        }
        await closing.value
        precondition(pending.source == 0 && pending.input == 0 && pending.output == 0 && !pending.connecting)
        // The entire test avoided creating a CoreMIDI client or opening any hardware port.
        precondition(Self.processClient == 0 && receiver.client == 0 && pending.client == 0)
        print("MIDI receiver: ACK ownership guards, physical removal recovery, archived cleanup uncertainty, stale removal rejection, bounded transition/error retention, canceled/overlapping connections, report migration and heartbeat preservation passed without hardware access.")
    }
}

@main enum MIDIReceiverReview {
    @MainActor static func main() async throws {
        guard let isolatedHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              isolatedHome.contains("timestick-receiver-review."),
              URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path == URL(fileURLWithPath: isolatedHome).resolvingSymlinksInPath().path else {
            fatalError("Run through run-midi-receiver-review.sh to isolate filesystem state.")
        }
        if CommandLine.arguments.contains("--fresh-export") {
            try await TimeStickMIDIReceiver.reviewMissingReportDirectory()
            return
        }
        try await TimeStickMIDIReceiver.reviewLifecycle()
        try await TimeStickMIDIReceiver.reviewContinuous()
        try await TimeStickMIDIReceiver.reviewGNSS()
        try await TimeStickMIDIReceiver.reviewSignedRAM()
        try await TimeStickMIDIReceiver.reviewDualRole()
        try await TimeStickMIDIReceiver.reviewAppServo()
        // The full retention archive is deliberately last: later saved-run scans
        // must not turn command-liveness fixtures into disk-throughput tests.
        try await TimeStickMIDIReceiver.reviewGrandmaster()
    }
}

extension TimeStickMIDIReceiver {
    @MainActor static func reviewMissingReportDirectory() async throws {
        let documents=FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("TimeCardStudio/TimeStick/Reports")
        // The runner guarantees an isolated temporary home before reaching this test.
        precondition(!FileManager.default.fileExists(atPath:documents.path))
        let receiver=TimeStickMIDIReceiver()
        var raw=[UInt8](repeating:0,count:94)
        raw[4]=0xcc;raw[5]=0x47;raw[6]=0x92;raw[8]=0x30;raw[9]=0x75
        raw[10]=31;raw[11]=42;raw[12]=1
        receiver.journal.receive(TimeStickMIDITelemetry(bytes:raw),at:100)
        receiver.total=1
        let exported=try receiver.exportRun()
        let value=try JSONSerialization.jsonObject(with:Data((exported["json"] as! String).utf8)) as! [String:Any]
        precondition(value["sessionID"] as? String==receiver.journal.id)
        precondition((value["samples"] as? [[String:Any]])?.count==1 && receiver.saveError==nil)
        precondition(FileManager.default.fileExists(atPath:receiver.reportURL.path))
        precondition(Self.processClient==0 && receiver.client==0)
        print("MIDI export: a fresh container without a report directory saves and exports its first measured run.")
    }
}

extension TimeStickMIDIReceiver {
    @MainActor static func reviewContinuous() async throws {
        final class Device {
            var extendedFirmware: Bool
            var negotiated=false, armed=false, dropFirstRenew=false
            var delayRenew=false, delayStart=false, dropAllRenew=false
            var rejectRenew=false, rejectStop=false
            var generation: UInt32=0, renewSequence: UInt32=0
            var acceptedRenewals=0, sent: [[UInt8]]=[]
            init(_ extended: Bool) { extendedFirmware=extended }
        }
        @MainActor func until(_ condition: () -> Bool) async {
            for _ in 0..<10000 { if condition() { return }; try? await Task.sleep(nanoseconds:1_000_000) }
            preconditionFailure("Continuous lifecycle test timed out")
        }
        @MainActor func prepared(_ model: Device) -> (TimeStickMIDIReceiver, Task<Void,Never>) {
            let r=TimeStickMIDIReceiver();r.source=1;r.destination=1;r.epoch=1;r.commandNonce=17
            r.deviceMAC=[0xcc,0x47,0x92,0,0x0f,0x52];r.lastArrival=ProcessInfo.processInfo.systemUptime
            r.transmit={ port, destination, bytes in
                precondition(port==0 && destination==1 && bytes.count==56)
                var raw:[UInt8]=[]
                for i in stride(from:7,to:55,by:2) { raw.append(bytes[i]|bytes[i+1]<<7) }
                precondition(TimeStickMIDIControl.crc(Array(raw.prefix(22)))==UInt16(raw[22])|UInt16(raw[23])<<8)
                model.sent.append(raw)
                func uint(_ offset:Int)->UInt32 { (0..<4).reduce(0){$0|UInt32(raw[offset+$1])<<(8*$1)} }
                let operation=raw[8], flags=raw[11], value=uint(12), seq=uint(4)
                if operation==1 && flags==1 {
                    guard model.extendedFirmware else { return noErr }
                    model.negotiated=true
                }
                if operation==2 {
                    precondition(!model.armed)
                    precondition(flags==1 ? model.negotiated && value==15 : value==60)
                    model.armed=true;model.generation+=1
                }
                if operation==3 { model.armed=false }
                if operation==4 {
                    precondition(flags==1 && value==model.generation && model.armed)
                    if seq != model.renewSequence { model.acceptedRenewals+=1;model.renewSequence=seq }
                    if model.dropAllRenew { return noErr }
                    if model.dropFirstRenew { model.dropFirstRenew=false;return noErr }
                }
                let firmwareError:UInt32=operation==4 && model.rejectRenew ? 73 : operation==3 && model.rejectStop ? 92 : 0
                var ack=[UInt8](repeating:0,count:32);ack.replaceSubrange(0..<9,with:raw[0..<9]);ack[10]=model.armed ? 2:9;ack[11]=1
                if firmwareError != 0 { ack[9]=5;ack[10]=9;ack.replaceSubrange(12..<16,with:TimeStickRAMPacket.little(firmwareError)) }
                for i in 0..<4 { ack[16+i]=UInt8(truncatingIfNeeded:model.generation>>(8*i)) }
                ack[20]=model.armed ? (model.negotiated ? 14:59):0
                ack.replaceSubrange(22..<28,with:r.deviceMAC!);ack[28]=42;ack[29]=model.negotiated ? 7:3;ack[30]=model.armed ? 0:1;ack[31]=model.armed ? 1:0
                if firmwareError != 0 { ack[30]=0 }
                let crc=TimeStickMIDIControl.crc(ack)
                let wire:[UInt8]=[0xf0,0x7d,0x54,0x53,0x4b,3,0x21]+(ack+[UInt8(truncatingIfNeeded:crc),UInt8(crc>>8)]).flatMap {[$0&127,$0>>7]}+[0xf7]
                let deliver={
                    var packets=MIDIPacketList()
                    withUnsafeMutablePointer(to:&packets) { pointer in
                        let first=MIDIPacketListInit(pointer)
                        _=MIDIPacketListAdd(pointer,MemoryLayout<MIDIPacketList>.size,first,0,wire.count,wire)
                        r.receive(pointer,generation:1)
                    }
                }
                if (operation==4 && model.delayRenew)||(operation==2 && model.delayStart) {
                    Task { @MainActor in try? await Task.sleep(nanoseconds:250_000_000);deliver() }
                } else { deliver() }
                return noErr
            }
            let heartbeat=Task { @MainActor in
                while !Task.isCancelled {
                    r.lock.withLock { r.lastArrival=ProcessInfo.processInfo.systemUptime }
                    do { try await Task.sleep(nanoseconds:100_000_000) } catch { return }
                }
            }
            return (r,heartbeat)
        }
        // Firmware9 ignores the reserved Identify flag. Restore a fresh legacy
        // status and retain finite60s behavior; no Start is implicit in discovery.
        let finite=Device(false), (old,oldHeartbeat)=prepared(finite)
        let legacy=try await old.command(operation:1)
        precondition(legacy["continuousSupported"] as? Bool==false && !old.continuousNegotiated)
        precondition(finite.sent.map{$0[8]}==[1,1,1] && finite.sent.map{$0[11]}==[0,1,0] && !finite.armed)
        _=try await old.command(operation:2);precondition(!old.continuousRun && old.renewalTask==nil)
        _=try await old.command(operation:3);await old.closeSession();oldHeartbeat.cancel()
        precondition(!finite.armed && !old.mayOwnActiveRun)

        let model=Device(true), (r,heartbeat)=prepared(model)
        let identified=try await r.command(operation:1)
        precondition(identified["continuousSupported"] as? Bool==true && r.continuousNegotiated && !model.armed)
        precondition(model.sent.map{$0[8]}==[1,1] && model.sent.map{$0[11]}==[0,1])
        _=try await r.command(operation:2)
        precondition(r.continuousRun && r.renewalGeneration==1 && r.renewalTask != nil)
        // The updater query shares the command lane and cannot run during timing.
        do { _=try await r.firmwareInfo();preconditionFailure("Firmware query during PTP") } catch {}
        await r.cancelRenewals()?.value
        model.dropFirstRenew=true
        _=try await r.sendCommand(operation:4,extended:true,generation:1)
        let renews=model.sent.filter{$0[8]==4}
        precondition(renews.count==2 && renews[0]==renews[1] && model.acceptedRenewals==1)
        let before=model.sent.count
        do { _=try await r.sendCommand(operation:4,extended:true,generation:2);preconditionFailure("Wrong run generation") } catch {}
        precondition(model.sent.count==before)
        // Exercise the actual3s scheduler, then cancel while its ACK is in flight.
        model.delayRenew=true;r.startRenewals(generation:1,session:1)
        await until { model.acceptedRenewals==2 && r.commandBusy }
        let count=model.sent.count
        let stopping=Task { @MainActor in try await r.command(operation:3) }
        try? await Task.sleep(nanoseconds:80_000_000)
        precondition(model.sent.count==count) // Stop waits for the pending renewal.
        _=try await stopping.value
        precondition(r.renewalTask==nil && !model.armed && !r.mayOwnActiveRun && !r.continuousRun)
        let stoppedCount=model.sent.count
        try? await Task.sleep(nanoseconds:100_000_000)
        precondition(model.sent.count==stoppedCount)
        await r.closeSession();heartbeat.cancel()

        // Failed keep-alives stop the device; restoring telemetry never auto-starts it.
        let silent=Device(true), (s,silentHeartbeat)=prepared(silent)
        _=try await s.command(operation:1);silent.dropAllRenew=true
        _=try await s.command(operation:2)
        await until { s.renewalError != nil && !s.commandBusy && !silent.armed }
        precondition(silent.sent.filter{$0[8]==2}.count==1 && silent.sent.last?[8]==3 && !s.mayOwnActiveRun)
        await s.closeSession();silentHeartbeat.cancel()

        // Preserve different renewal and Stop rejections in the exported report.
        // A Stop error can report armed=false without confirming hardware cleanup.
        let rejected=Device(true), (d,rejectedHeartbeat)=prepared(rejected)
        _=try await d.command(operation:1)
        rejected.rejectRenew=true;rejected.rejectStop=true;d.total=1
        _=try await d.command(operation:2)
        await until { d.shutdownError != nil && !d.commandBusy }
        precondition(d.renewalError?.contains("firmware error 73")==true)
        precondition(d.shutdownError?.contains("firmware error 92")==true && d.mayOwnActiveRun)
        let rejectedCount=rejected.sent.count
        try await Task.sleep(nanoseconds:3_200_000_000)
        precondition(rejected.sent.count==rejectedCount, "A failed renewal and Stop must terminate the renewal loop")
        do { _=try await d.command(operation:3);preconditionFailure("Rejected Stop was accepted") }
        catch { precondition(error.localizedDescription.contains("firmware error 92")) }
        precondition(d.renewalTask==nil && d.mayOwnActiveRun)
        var failedReport=try JSONSerialization.jsonObject(with:Data((try d.exportRun()["json"] as! String).utf8)) as! [String:Any]
        precondition((failedReport["renewalError"] as? String)?.contains("firmware error 73")==true)
        precondition((failedReport["shutdownError"] as? String)?.contains("firmware error 92")==true)
        precondition((failedReport["shutdownError"] as? String)?.contains("cleanup remains unverified")==true)
        precondition((failedReport["shutdownError"] as? String)?.contains("will expire") != true)
        await d.closeSession();rejectedHeartbeat.cancel()
        failedReport=try JSONSerialization.jsonObject(with:Data((try d.exportRun()["json"] as! String).utf8)) as! [String:Any]
        precondition((failedReport["shutdownError"] as? String)?.contains("firmware error 92")==true)
        precondition(d.source==0 && d.mayOwnActiveRun)
        precondition(failureDetail(NSError(domain:"test",code:1,userInfo:[NSLocalizedDescriptionKey:String(repeating:"x",count:2000)])).count==768)

        // Closing during an accepted Start cancels future renewals and confirms Stop.
        let closing=Device(true), (c,closingHeartbeat)=prepared(closing)
        _=try await c.command(operation:1);closing.delayStart=true
        let starting=Task { @MainActor in try await c.command(operation:2) }
        await until { closing.armed && c.commandBusy }
        await c.closeSession();_=try await starting.value;closingHeartbeat.cancel()
        precondition(!closing.armed && c.renewalTask==nil && c.source==0 && !c.mayOwnActiveRun)
        precondition(closing.sent.filter{$0[8]==4}.isEmpty && closing.sent.last?[8]==3)
        precondition(Self.processClient==0 && r.client==0 && old.client==0 && c.client==0)
        print("Continuous receiver: legacy fallback, opt-in, generation-bound exact retry,3s renewal, command serialization, retained rejection details, no renewals after failure and in-flight Stop/close passed without hardware access.")
    }
}
