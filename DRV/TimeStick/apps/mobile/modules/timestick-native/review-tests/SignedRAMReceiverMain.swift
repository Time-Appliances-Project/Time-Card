import Foundation
import CoreMIDI

extension TimeStickMIDIReceiver {
    @MainActor static func reviewSignedRAM() async throws {
        precondition(CommandLine.arguments.count == 3)
        let fixture = try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))) as! [String:Any]
        func fromHex(_ value: String) -> [UInt8] {
            let b=Array(value.utf8);return stride(from:0,to:b.count,by:2).map { UInt8(String(decoding:b[$0..<$0+2],as:UTF8.self),radix:16)! }
        }
        let manifest=Array((fixture["manifest"] as! String).utf8), proof=fromHex(fixture["signature"] as! String), payload=fromHex(fixture["payload"] as! String)
        let container=Data(Array("TSTKRM01".utf8)+TimeStickRAMPacket.little(UInt32(manifest.count))+[0x80,1,0,0]+manifest+proof+payload)
        let wrapper=String(decoding:try JSONSerialization.data(withJSONObject:["format":"timestick-signed-ram-v1","packageBase64":container.base64EncodedString()]),as:UTF8.self)
        do { _=try TimeStickRAMLoadInput(json:wrapper,appVersion:"1.1.1");preconditionFailure("Empty RAM trust admitted a release") } catch {}
        let input=try TimeStickRAMLoadInput(json:wrapper,appVersion:"1.1.1",trustedRAMKeys:["test-key":Data(fromHex(fixture["publicDER"] as! String))])
        let replies=(fixture["frames"] as! [[String:String]]).map { frame -> TimeStickRAMAuthPacket in
            let raw=fromHex(frame["response"]!), wire=TimeStickRAMAuthPacket.prefix+raw.flatMap { [$0&127,$0>>7] }+[0xf7]
            return TimeStickRAMAuthPacket.decode(wire)!
        }
        let transferManifest=Array(replies.first(where:{$0.operation==0x12})!.body.dropFirst(12))
        let identity=try TimeStickRAMAuthDevice(replies[0].body)
        let selectedMAC=identity.mac.map {String(format:"%02x",$0)}.joined(separator:":")
        for fields in [["mac":"00:00:00:00:00:00","serial":"VALID"],["mac":"01:00:00:00:00:01","serial":"VALID"],["mac":selectedMAC,"serial":"bad\n"],["mac":selectedMAC,"serial":identity.serial,"extra":"invalid"]] {
            do {_=try TimeStickRAMExpectedDevice(fields);preconditionFailure("Malformed selected identity accepted")} catch {}
        }
        for scenario in ["query-only","query-timing","normal","bound-normal","wrong-selected-mac","wrong-selected-serial","cancel-auth","cancel-after-handoff","reject-auth","handoff-timeout"] {
            let receiver=TimeStickMIDIReceiver();receiver.source=1;receiver.destination=2;receiver.epoch=1
            receiver.deviceMAC=Array(transferManifest.prefix(6))
            var auth:[TimeStickRAMAuthPacket]=[],ram:[TimeStickRAMPacket]=[]
            func feed(_ bytes:[UInt8],generation:UInt64=1) {
                let size=MemoryLayout<MIDIPacketList>.size+bytes.count, memory=UnsafeMutableRawPointer.allocate(byteCount:size,alignment:MemoryLayout<MIDIPacketList>.alignment)
                defer {memory.deallocate()}
                let list=memory.bindMemory(to:MIDIPacketList.self,capacity:1),first=MIDIPacketListInit(list)
                _ = MIDIPacketListAdd(list,size,first,0,bytes.count,bytes)
                receiver.receive(list,generation:generation)
            }
            receiver.transmit={_,_,wire in
                if let q=TimeStickRAMAuthPacket.decode(wire,response:false) {
                    auth.append(q)
                    if scenario=="query-timing" {
                        precondition(q.operation==1)
                        receiver.lastArrival=ProcessInfo.processInfo.systemUptime
                        return noErr
                    }
                    var body:[UInt8]
                    if q.operation==1 {body=replies[0].body;body[4]=0;body.replaceSubrange(8..<12,with:TimeStickRAMPacket.little(10000))}
                    else if q.operation==0x14 {body=[0,0,5,0,0,0,0,0,0,0,0,0]}
                    else {body=replies[Int(q.request)-2].body}
                    if scenario=="query-only" {body[5]=0;body.replaceSubrange(12..<16,with:[0,0,0,0])}
                    if scenario=="cancel-auth" && q.operation==0x11 {receiver.cancelRAMLoad()}
                    if scenario=="cancel-after-handoff" && q.operation==0x13 {receiver.cancelRAMLoad()}
                    if scenario=="reject-auth" && q.operation==0x12 {body[0]=4}
                    let response=TimeStickRAMAuthPacket(operation:q.operation,request:q.request,owner:q.owner,body:body)
                    // A stale callback and a foreign owner cannot satisfy this pending request.
                    feed(response.wire(response:true)!,generation:0);precondition(receiver.ramAuthReply==nil)
                    feed(TimeStickRAMAuthPacket(operation:q.operation,request:q.request,owner:UUID(),body:body).wire(response:true)!);precondition(receiver.ramAuthReply==nil)
                    feed(response.wire(response:true)!)
                } else if let q=TimeStickRAMPacket.decode(wire,response:false) {
                    ram.append(q);let body:[UInt8]
                    // An acknowledged authorization handoff can still leave a silent
                    // transport. It must not be diagnosed as missing provisioning.
                    if scenario=="handoff-timeout" && q.operation==1 { return noErr }
                    switch q.operation {
                    case 1:body=[0,0,0,0,0,0,1,0,128,0]+transferManifest
                    case 2:body=[0,1,0,0,0,0]
                    case 3:body=[0,1]+TimeStickRAMPacket.little(TimeStickRAMPacket.uint(q.body,0)+UInt32(q.body.count-4))
                    case 4:body=[0,2]+TimeStickRAMPacket.little(UInt32(payload.count))
                    case 5:body=[0,3]+TimeStickRAMPacket.little(UInt32(payload.count))
                    case 6:body=[0,4,0,0,0,0]
                    default:preconditionFailure("Unexpected RAM command")
                    }
                    feed(TimeStickRAMPacket(operation:q.operation,request:q.request,owner:q.owner,body:body).wire(response:true)!)
                } else {preconditionFailure("Unexpected wire protocol")}
                return noErr
            }
            do {
                if scenario=="query-timing" {
                    do { _=try await receiver.ramFirmwareInfo();preconditionFailure("Running timing image accepted as bootstrap") }
                    catch {precondition(error.localizedDescription.contains("Timing firmware is already running"))}
                    precondition(auth.count==1 && auth[0].operation==1 && ram.isEmpty && !receiver.commandBusy)
                    precondition(receiver.ramAuthPending==nil);continue
                }
                if scenario=="query-only" {
                    let info=try await receiver.ramFirmwareInfo()
                    precondition(info["signedRAMSupported"] as? Bool == false && info["minimumReleaseCounter"] as? Int == 0)
                    precondition(auth.count==1 && auth[0].operation==1 && auth[0].body.isEmpty && ram.isEmpty)
                    precondition(!receiver.commandBusy);continue
                }
                let expected:TimeStickRAMExpectedDevice? = ["bound-normal","wrong-selected-mac","wrong-selected-serial"].contains(scenario) ? try TimeStickRAMExpectedDevice(["mac":scenario=="wrong-selected-mac" ? "02:00:00:00:00:01":selectedMAC,"serial":scenario=="wrong-selected-serial" ? "OTHER":identity.serial]) : nil
                let result=try await receiver.loadRAM(input,expected:expected)
                precondition(["normal","bound-normal"].contains(scenario) && result["activationAcknowledged"] as? Bool == true && result["bootVerified"] as? Bool == false)
                precondition(auth.last?.operation==0x13 && ram.first?.operation==1 && ram.first?.request==(auth.last!.request+1))
                precondition(ram.allSatisfy { $0.owner==auth.first!.owner })
            } catch {
                precondition(!["normal","bound-normal"].contains(scenario),error.localizedDescription)
                if scenario=="wrong-selected-mac" {precondition(auth.isEmpty && ram.isEmpty)}
                else if scenario=="wrong-selected-serial" {precondition(auth.map(\.operation)==[1] && ram.isEmpty)}
                else if scenario=="cancel-after-handoff" {precondition(auth.last?.operation==0x13 && ram.map(\.operation)==[6])}
                else if scenario=="handoff-timeout" {
                    precondition(error.localizedDescription.contains("did not respond to the firmware loader"))
                    precondition(!error.localizedDescription.contains("needs initial bootstrap provisioning"))
                    precondition(auth.filter { $0.operation==0x13 }.count==1)
                    precondition(ram.map(\.operation)==[1,6])
                    precondition(receiver.ramStatus()["phase"] as? String=="cancelled")
                }
                else {precondition(auth.last?.operation==0x14 && ram.isEmpty)}
            }
            precondition(!receiver.commandBusy && receiver.ramAuthPending==nil && receiver.ramPending==nil)
            precondition(Self.processClient==0 && receiver.client==0)
        }
        print("Signed RAM receiver integration: fail-closed input, TBA1 to TVR1, owner continuity, running-image identification, stale/foreign replies, auth cancellation, post-handoff cancellation, silent transport without upload or activation, and device refusal passed without USB access.")
    }
}
