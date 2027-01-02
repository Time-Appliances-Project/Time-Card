import Foundation
import CoreMIDI
extension TimeStickMIDIReceiver {
 @MainActor static func reviewGNSS() async throws {
  final class Model {var available=true,supportedBoard=true,active=false,conflict=false,dropRenew=false,delayStart=false;var idleFlags:UInt8=4;var baud:UInt32=0,generation:UInt32=0,renewSequence:UInt32=0;var renewals=0;var sent:[[UInt8]]=[]
    var sharedIO=false
    var ppsValue:UInt32=0
  }
  func put(_ raw:inout[UInt8],_ at:Int,_ value:UInt32,_ count:Int=4){for i in 0..<count{raw[at+i]=UInt8(truncatingIfNeeded:value>>(i*8))}}
  func deliver(_ r:TimeStickMIDIReceiver,_ version:UInt8,_ kind:UInt8,_ raw:[UInt8]){
   let crc=TimeStickMIDIControl.crc(raw), wire:[UInt8]=[0xf0,0x7d,0x54,0x53,0x4b,version,kind]+(raw+[UInt8(truncatingIfNeeded:crc),UInt8(crc>>8)]).flatMap{[$0&127,$0>>7]}+[0xf7]
   var list=MIDIPacketList();withUnsafeMutablePointer(to:&list){p in let first=MIDIPacketListInit(p);_=MIDIPacketListAdd(p,MemoryLayout<MIDIPacketList>.size,first,0,wire.count,wire);r.receive(p,generation:1)}
  }
  @MainActor func prepare(_ model:Model)->(TimeStickMIDIReceiver,Task<Void,Never>){
   let r=TimeStickMIDIReceiver();r.source=1;r.destination=1;r.epoch=1;r.commandNonce=17;r.commandSequence=44;r.commandOperation=1;r.deviceMAC=[0xcc,0x47,0x92,0,0x0f,0x52];r.lastArrival=ProcessInfo.processInfo.systemUptime
   r.transmit={port,_,wire in
    precondition(port==0 && [UInt8(5),UInt8(6)].contains(wire[5]) && wire[6]==0x40 && wire.count==56)
    // Legacy firmware ignores the v6 capability query. The receiver must retry v5.
    if wire[5]==6 && !model.sharedIO {return noErr}
    var raw:[UInt8]=[];for i in stride(from:7,to:51,by:2){raw.append(wire[i]|wire[i+1]<<7)}
    precondition(raw[9]==1&&raw[10]==0&&raw[11]==0);model.sent.append(raw)
    guard model.available else{return noErr}
    func get(_ at:Int)->UInt32{(0..<4).reduce(0){$0|UInt32(raw[at+$1])<<(8*$1)}}
    let operation=raw[8],value=get(12),seq=get(4);var result:UInt8=0
    if wire[5]==6 {
     if operation==5 {
      precondition(value==14 || value==0)
      model.active=value != 0
      if model.active {model.ppsValue=value;model.generation+=1}
     }
     if operation==4 {
      precondition(model.active && value==model.generation)
      model.renewals+=1
     }
     var ack=[UInt8](repeating:0,count:80)
     ack.replaceSubrange(0..<9,with:raw[0..<9])
     ack[11]=1;ack[40]=1;ack[41]=6
     put(&ack,28,model.generation)
     ack.replaceSubrange(32..<38,with:r.deviceMAC!)
     ack[48]=model.active ? 2:0
     ack[49]=UInt8((model.ppsValue>>2)&1)
     ack[50]=UInt8((model.ppsValue>>3)&1)
     if model.active {
      put(&ack,42,15,2)
      ack[51]=1
      put(&ack,52,UInt32(model.renewals+1))
      put(&ack,60,123)
      put(&ack,70,25,2)
     }
     ack[77]=7;ack[78]=31
     deliver(r,6,0x41,ack)
     return noErr
    }
    if operation==2 {if model.conflict{result=3}else{precondition(!model.active);model.active=true;model.baud=value;model.generation+=1}}
    if operation==3 {model.active=false}
    if operation==4 {precondition(model.active&&value==model.generation);if model.renewSequence != seq{model.renewals+=1;model.renewSequence=seq};if model.dropRenew{model.dropRenew=false;return noErr}}
    var ack=[UInt8](repeating:0,count:48);ack.replaceSubrange(0..<9,with:raw[0..<9]);ack[9]=model.supportedBoard ? result:2;ack[10]=model.active ? 1:0;ack[11]=model.supportedBoard ? 1:0;put(&ack,12,model.baud);put(&ack,28,model.generation);ack.replaceSubrange(32..<38,with:r.deviceMAC!);put(&ack,38,model.baud==0 ? 0:217,2);ack[40]=1;ack[41]=model.supportedBoard ? (model.active ? 7:model.idleFlags):0;ack[42]=model.active ? 14:0
    if operation==2&&model.delayStart{Task{@MainActor in try? await Task.sleep(nanoseconds:250_000_000);deliver(r,5,0x41,ack)}}else{deliver(r,5,0x41,ack)}
    return noErr
   }
   let heartbeat=Task{@MainActor in while !Task.isCancelled{r.lock.withLock{r.lastArrival=ProcessInfo.processInfo.systemUptime};do{try await Task.sleep(nanoseconds:100_000_000)}catch{return}}}
   return(r,heartbeat)
  }
  var pps = TimeStickGNSSState()
  var ppsStatus = [UInt8](repeating: 0, count: 80)
  ppsStatus[8] = 5
  ppsStatus[11] = 1
  ppsStatus.replaceSubrange(32..<38, with: [0xcc, 0x47, 0x92, 0, 0x0f, 0x52])
  ppsStatus[48] = 1
  ppsStatus[49] = 1
  ppsStatus[78] = 31
  put(&ppsStatus, 4, 1)
  pps.receiveStatus(TimeStickGNSSPacket(version: 6, kind: 0x41, raw: ppsStatus), at: 0)
  let originalHistory = pps.snapshot(now: 0, mayOwnRX: true, error: nil)["ppsHistory"] as! [String: Any]
  ppsStatus[8] = 4
  ppsStatus[51] = 1
  put(&ppsStatus, 4, 2)
  put(&ppsStatus, 52, 1)
  put(&ppsStatus, 56, 42)
  put(&ppsStatus, 60, UInt32.max)
  put(&ppsStatus, 64, 0xffff, 2)
  let firstPulse = TimeStickGNSSPacket(version: 6, kind: 0x41, raw: ppsStatus)
  pps.receiveStatus(firstPulse, at: 1)
  pps.receiveStatus(firstPulse, at: 1.4)
  ppsStatus[48] = 0
  ppsStatus[51] = 0
  ppsStatus[8] = 3
  put(&ppsStatus, 4, 3)
  pps.receiveStatus(TimeStickGNSSPacket(version: 6, kind: 0x41, raw: ppsStatus), at: 2)
  let history = pps.snapshot(now: 2, mayOwnRX: false, error: nil)["ppsHistory"] as! [String: Any]
  let captures = history["samples"] as! [[String: Any]]
  precondition(history["id"] as? String == originalHistory["id"] as? String && captures.count == 1)
  precondition(captures[0]["seconds"] as? String == "281474976710655" && captures[0]["nanoseconds"] as? UInt32 == 42)
  ppsStatus[8] = 5
  ppsStatus[48] = 1
  put(&ppsStatus, 4, 4)
  put(&ppsStatus, 52, 0)
  pps.receiveStatus(TimeStickGNSSPacket(version: 6, kind: 0x41, raw: ppsStatus), at: 3)
  let restarted = pps.snapshot(now: 3, mayOwnRX: true, error: nil)["ppsHistory"] as! [String: Any]
  precondition(restarted["id"] as? String != history["id"] as? String && (restarted["samples"] as! [[String: Any]]).isEmpty)

  let oldModel=Model();oldModel.available=false;let(old,oldBeat)=prepare(oldModel)
  precondition((old.snapshot()["gnss"] as! [String:Any])["availability"] as! String=="unknown")
  let unsupported=try await old.gnssCommand(operation:"identify",baudRate:nil)
  precondition(unsupported["availability"] as! String=="unsupported" && !old.mayOwnGNSS)
  do{_=try await old.gnssCommand(operation:"start",baudRate:9600);preconditionFailure("Old firmware Start")}catch{}
  precondition(oldModel.sent.count==1);await old.closeSession();oldBeat.cancel()

  let genericModel=Model();genericModel.supportedBoard=false;let(generic,genericBeat)=prepare(genericModel)
  let genericInfo=try await generic.gnssCommand(operation:"identify",baudRate:nil)
  precondition(genericInfo["availability"] as! String=="unsupported" && generic.gnssReply?.result==2 && !generic.mayOwnGNSS)
  do{_=try await generic.gnssCommand(operation:"start",baudRate:9600);preconditionFailure("Unsupported board Start")}catch{}
  precondition(genericModel.sent.count==1);await generic.closeSession();genericBeat.cancel()

  let model=Model();let(r,beat)=prepare(model)
  let info=try await r.gnssCommand(operation:"identify",baudRate:nil)
  precondition(info["availability"] as! String=="available" && !model.active && r.commandSequence==44 && r.gnssReply?.raw[41]==4)
  var ptp=[UInt8](repeating:0,count:32);put(&ptp,0,17);put(&ptp,4,44);ptp[8]=1;ptp[10]=9;ptp[11]=1;ptp.replaceSubrange(22..<28,with:r.deviceMAC!);ptp[28]=42;ptp[29]=3;ptp[30]=1
  deliver(r,3,0x21,ptp);precondition(r.control?.sequence==44)
  // An idle capability reply can age while the user picks a baud rate.
  r.gnssState.receiveStatus(r.gnssReply!,at:ProcessInfo.processInfo.systemUptime-4)
  let beforeStartQueries=model.sent.filter{$0[8]==1}.count
  _=try await r.gnssCommand(operation:"start",baudRate:9600)
  precondition(model.sent.filter{$0[8]==1}.count==beforeStartQueries+1)
  precondition(model.active&&r.mayOwnGNSS&&r.gnssRenewalTask != nil && r.commandSequence==44)
  do{_=try await r.firmwareInfo();preconditionFailure("Updater query during GNSS RX")}catch{}
  await r.cancelGNSSRenewals()?.value;model.dropRenew=true;_=try await r.sendGNSS(operation:4,value:1)
  let renew=model.sent.filter{$0[8]==4};precondition(renew.count==2&&renew[0]==renew[1]&&model.renewals==1)
  let count=model.sent.count;do{_=try await r.sendGNSS(operation:4,value:2);preconditionFailure("Wrong GNSS generation")}catch{};precondition(model.sent.count==count)
  var data=[UInt8](repeating:0,count:64);put(&data,0,1);put(&data,4,1);data[8]=3;data.replaceSubrange(10..<16,with:r.deviceMAC!);data[20]=65;data[21]=13;data[22]=10
  data[15]^=1;deliver(r,5,0x42,data);precondition((r.gnssState.snapshot(now:0,mayOwnRX:true,error:nil)["chunks"] as! [[String:Any]]).isEmpty)
  data[15]^=1;deliver(r,5,0x42,data);precondition((r.gnssState.snapshot(now:0,mayOwnRX:true,error:nil)["chunks"] as! [[String:Any]]).count==1 && r.journal.uniqueCount==0 && r.total==0)
  _=try await r.gnssCommand(operation:"stop",baudRate:nil);precondition(!model.active && !r.mayOwnGNSS && r.gnssRenewalTask==nil)
  model.conflict=true
  do{_=try await r.gnssCommand(operation:"start",baudRate:9600);preconditionFailure("PPS conflict allowed")}catch{precondition(error.localizedDescription.contains("conflicts"))}
  precondition(!model.active);_=try await r.gnssCommand(operation:"stop",baudRate:nil)
  await r.closeSession();beat.cancel()

  let outputModel=Model();outputModel.sharedIO=true
  let (output,outputBeat)=prepare(outputModel)
  _=try await output.gnssCommand(operation:"identify",baudRate:nil)
  var runningPTP=ptp;runningPTP[10]=2;runningPTP[11]=3;runningPTP[29]=31;runningPTP[30]=0;runningPTP[31]=1
  put(&runningPTP,16,9)
  deliver(output,3,0x21,runningPTP)
  precondition(output.control?.bytes==runningPTP)
  output.mayOwnActiveRun=true
  // A user can finish checking PTP after the idle PPS readback expires.
  output.gnssState.receiveStatus(output.gnssReply!,at:ProcessInfo.processInfo.systemUptime-4)
  let outputOptions: [String:Any]=["mode":"output","connector":"ufl","polarity":1]
  let applied=try await output.gnssCommand(operation:"pps",baudRate:nil,options:outputOptions)
  precondition(outputModel.sent.map{$0[8]}==[1,1,5])
  precondition((applied["pps"] as? [String:Any])?["mode"] as? String=="output")
  do {
   _=try await output.gnssCommand(operation:"start",baudRate:9600)
   preconditionFailure("Serial receive should stay blocked during the app servo run")
  } catch {precondition(error.localizedDescription.contains("Stop the app servo"))}
  let refreshDeadline=ProcessInfo.processInfo.systemUptime+2.5
  while outputModel.renewals<2 && ProcessInfo.processInfo.systemUptime<refreshDeadline {
   try await Task.sleep(nanoseconds:25_000_000)
  }
  let refreshed=output.snapshot()["gnss"] as! [String:Any]
  precondition(outputModel.renewals>=2 && (refreshed["statusAgeSeconds"] as! TimeInterval)<1)
  precondition((refreshed["pps"] as? [String:Any])?["mode"] as? String=="output")
  precondition(refreshed["ppsHistory"]==nil && refreshed["error"]==nil && output.control?.bytes==runningPTP)
  let off=try await output.gnssCommand(operation:"pps",baudRate:nil,
                                       options:["mode":"off","connector":"ufl","polarity":1])
  precondition((off["pps"] as? [String:Any])?["mode"] as? String=="off" && output.gnssRenewalTask==nil)
  precondition(!output.mayOwnGNSS && output.mayOwnActiveRun && output.control?.bytes==runningPTP)
  output.mayOwnActiveRun=false
  await output.closeSession();outputBeat.cancel()

  let stopping=Model();let(st,stBeat)=prepare(stopping)
  deliver(st,3,0x21,ptp)
  _=try await st.gnssCommand(operation:"identify",baudRate:nil)
  _=try await st.gnssCommand(operation:"start",baudRate:9600)
  let ioTransmit=st.transmit
  var stopOrder:[String]=[]
  st.transmit={port,destination,wire in
   if wire[5]==3 && wire[6]==0x20 {
    precondition(!stopping.active && st.gnssRenewalTask==nil)
    stopOrder.append("ptp")
    var raw:[UInt8]=[];for i in stride(from:7,to:39,by:2){raw.append(wire[i]|wire[i+1]<<7)}
    precondition(raw[8]==3)
    var ack=[UInt8](repeating:0,count:32);ack.replaceSubrange(0..<9,with:raw[0..<9]);ack[10]=9;ack[11]=1
    ack.replaceSubrange(22..<28,with:st.deviceMAC!);ack[28]=42;ack[29]=3;ack[30]=1
    deliver(st,3,0x21,ack);return noErr
   }
   stopOrder.append("io");return ioTransmit(port,destination,wire)
  }
  let stopped=try await st.command(operation:3)
  precondition(stopOrder==["io","ptp"] && stopped["nominalAndBuffersRestored"] as? Bool==true && !st.mayOwnGNSS)
  await st.closeSession();stBeat.cancel()

  let closing=Model();let(c,closingBeat)=prepare(closing)
  _=try await c.gnssCommand(operation:"identify",baudRate:nil);closing.delayStart=true
  let starting=Task{@MainActor in try await c.gnssCommand(operation:"start",baudRate:115200)}
  for _ in 0..<1000{if closing.active&&c.commandBusy{break};try? await Task.sleep(nanoseconds:1_000_000)}
  precondition(closing.active&&c.commandBusy);await c.closeSession();_=try await starting.value;closingBeat.cancel()
  precondition(!closing.active && !c.mayOwnGNSS && c.gnssRenewalTask==nil && c.source==0 && closing.sent.last?[8]==3)
  precondition(Self.processClient==0)
  print("GNSS receiver: PPS output apply, keep-alive and Off with PTP running, GNSS RX, legacy fallback, source filtering, serial conflicts and session cleanup passed without hardware access.")
 }
}
