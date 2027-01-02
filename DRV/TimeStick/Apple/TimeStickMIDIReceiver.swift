import Foundation
import CoreMIDI

final class TimeStickMIDIReceiver: @unchecked Sendable {
    // CoreMIDI warns that disposing the final client can prevent this process
    // from creating another client on iOS. The system retires it at app exit.
    @MainActor private static var processClient: MIDIClientRef = 0
    private final class WeakReceiver {
        weak var value: TimeStickMIDIReceiver?
        init(_ value: TimeStickMIDIReceiver) { self.value = value }
    }
    @MainActor private static var processReceivers: [WeakReceiver] = []
    private let lock = NSLock()
    private var client: MIDIClientRef = 0
    private var input: MIDIPortRef = 0
    private var source: MIDIEndpointRef = 0
    private var observedSource: MIDIEndpointRef = 0
    private var observedObjects: Set<MIDIObjectRef> = []
    private var observedSince: TimeInterval = 0
    private var output: MIDIPortRef = 0
    private var destination: MIDIEndpointRef = 0
    private var clockFramer = TimeStickClockFramer()
    private var clockReply: (raw: [UInt8], timestamp: UInt64, callback: UInt64)?
    private var clockSupported = false
    @MainActor var clockConnectionClosed: () -> Void = {}
    private var clockPreviousProfile: UInt8?
    private var controlFramer = TimeStickMIDIControlFramer()
    private var ramFramer = TimeStickRAMFramer()
    private var ramPending: TimeStickRAMPacket?
    private var ramReply: TimeStickRAMPacket?
    private var ramAuthFramer = TimeStickRAMAuthFramer()
    private var ramAuthPending: TimeStickRAMAuthPacket?
    private var ramAuthReply: TimeStickRAMAuthPacket?
    private var ramCancelled = false
    private var ramProgress: [String:Any] = ["phase":"idle","completedBytes":0,"totalBytes":0]
    private var firmwareFramer = TimeStickFirmwareFramer()
    private var gnssFramer = TimeStickGNSSFramer()
    private var gnssState = TimeStickGNSSState()
    private var gnssReply: TimeStickGNSSPacket?
    private var gnssSequence: UInt32 = 0
    private var gnssOperation: UInt8 = 0
    private var gnssProtocolVersion: UInt8 = 6
    private var clockPTMIdentifiedRun: UInt32?
    private var mayOwnGNSS = false
    private var gnssError: String?
    @MainActor private var gnssRenewalTask: Task<Void,Never>?
    private var firmwarePending: TimeStickFirmwarePacket?
    private var firmwareDeviceInfo: [String:Any]?
    private var firmwareInfoArrival: TimeInterval?
    private var firmwareTransferID: UUID?
    private var firmwareReply: TimeStickFirmwarePacket?
    private var control: TimeStickMIDIControl?
    private var deviceProfile: UInt8?
    private var selectedProfile: UInt8?
    private var dualRoleNegotiated = false
    private var roleGeneration: UInt32?
    private var commandProfile: UInt8 = 1
    private var controlArrival: TimeInterval?
    private var appServoSupported: Bool?
    private var appServoConfig: TimeStickAppServoConfig = {
        if let data=UserDefaults.standard.data(forKey:"TimeStickAppServo.v1"),
           let value=try? JSONDecoder().decode(TimeStickAppServoConfig.self,from:data).validated() {return value}
        return TimeStickAppServoConfig()
    }()
    private var appServoStatus: [String:Any] = ["state":"idle"]
    private var appServoRuns: [[String:Any]] = []
    private var appServoEvents: [[String:Any]] = []
    private var appServoEventsDropped = 0
    private var appServoRunConfigsDropped = 0
    private var appServoRow: TimeStickMIDITelemetry?
    @MainActor private var appServoTask: Task<Void,Never>?
    private var domainSupported: Bool?
    private var domainUnconfirmed = false
    private var exchangeRateHz: Int?
    private var exchangeRateSupported: Bool?
    private var controlEvents: [[String: Any]] = []
    private var controlEventsDropped = 0
    private var commandNonce: UInt32 = 0
    private var commandSequence: UInt32 = 0
    private var commandOperation: UInt8 = 0
    private var commandBusy = false
    private var mayOwnActiveRun = false
    private var shutdownError: String?
    private var detachedShutdownError: String?
    private var interruptionReason: String?
    // Native ownership covers both roles and a Start whose reply is still pending.
    // The app supplies its screen/process activity policy; headless tools need none.
    @MainActor var runActivityChanged: (Bool) -> Void = { _ in }
    @MainActor private func refreshRunActivity() {
        runActivityChanged(lock.withLock { source != 0 && (mayOwnActiveRun || mayOwnGNSS) })
    }
    @MainActor func noteBackgroundInterruption() {
        lock.withLock {
            if source != 0 && mayOwnActiveRun {
                interruptionReason = "Time Card Studio requested Stop because the app entered the background (screen lock or switching apps). Reconnect before starting another run."
                checkpoint(force: true)
            }
        }
    }
    private var continuousNegotiated = false
    private var negotiationAttempted = false
    private var continuousRun = false
    private var renewalGeneration: UInt32 = 0
    private var renewalError: String?
    @MainActor private var renewalTask: Task<Void, Never>?
    // A single send seam keeps packet construction and lifecycle tests independent of hardware.
    private var transmit: (MIDIPortRef, MIDIEndpointRef, [UInt8]) -> OSStatus = { port, destination, bytes in
        let capacity=MemoryLayout<MIDIPacketList>.size + bytes.count
        let memory=UnsafeMutableRawPointer.allocate(byteCount:capacity,alignment:MemoryLayout<MIDIPacketList>.alignment)
        defer { memory.deallocate() }
        let list=memory.bindMemory(to:MIDIPacketList.self,capacity:1), first=MIDIPacketListInit(memory.assumingMemoryBound(to:MIDIPacketList.self))
        _ = MIDIPacketListAdd(list,capacity,first,0,bytes.count,bytes)
        return MIDISend(port,destination,list)
    }
    @MainActor private var connectionIntent: UInt64 = 0
    @MainActor private var connecting = false
    @MainActor private var closingTask: Task<Void, Never>?
    private var deviceMAC: [UInt8]?
    private var epoch: UInt64 = 0
    private var framer = TimeStickMIDIFramer()
    private var gmFramer = TimeStickMIDIGMFramer()
    private var gmJournal = TimeStickMIDIGMJournal()
    private var lastGMSequence: UInt32?
    private var received: [[String: Any]] = []
    private var lastSequence: UInt32?
    private var lastArrival: TimeInterval?
    private var total = 0
    private var connectedName: String?
    private var journal = TimeStickMIDIJournal()
    private var checkpointAt: TimeInterval = 0
    private var checkpointFrames = -1
    private var checkpointControl: UInt32?
    private var saveError: String?
    private let runStore = TimeStickMIDIRunStore()
    private struct PendingReport: @unchecked Sendable {
        let value: [String: Any]
        let session: String
    }
    private var pendingReport: PendingReport?
    private var writerActive = false
    private let writer = DispatchQueue(label: "org.ispcs.timestick.midi-report")
    // Writer-queue state survives connection resets until a complete save succeeds.
    // Export must not mistake an older on-disk snapshot for a failed checkpoint.
    private var reportWriteError: String?
    private let reportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("TimeCardStudio/TimeStick/Reports", isDirectory: true)
        .appendingPathComponent("timestick-midi-last-run.json")
    init() {
        let store=runStore, oldReport=reportURL
        writer.async {
            // Preserve the measured report from older app versions before a new heartbeat arrives.
            if let size=try? oldReport.resourceValues(forKeys:[.fileSizeKey]).fileSize,
               size <= 16*1024*1024, let data=try? Data(contentsOf:oldReport) { _ = try? store.save(data) }
        }
    }
    private func property(_ ref: MIDIObjectRef, _ key: CFString) -> String {
        var text: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(ref,key,&text) == noErr, let text else { return "" }
        return text.takeRetainedValue() as String
    }
    private func uid(_ ref: MIDIObjectRef) -> Int32 {
        var id: Int32 = 0; _ = MIDIObjectGetIntegerProperty(ref,kMIDIPropertyUniqueID,&id); return id
    }
    private func physical(_ ref: MIDIEndpointRef) -> Bool {
        var entity: MIDIEntityRef = 0, device: MIDIDeviceRef = 0, offline: Int32 = 0
        guard MIDIEndpointGetEntity(ref,&entity) == noErr, entity != 0,
              MIDIEntityGetDevice(entity,&device) == noErr, device != 0 else { return false }
        _ = MIDIObjectGetIntegerProperty(device,kMIDIPropertyOffline,&offline)
        return offline == 0
    }
    @MainActor private func ensureClient() throws {
        if client != 0 { return }
        if Self.processClient == 0 {
            var created: MIDIClientRef = 0
            let status = MIDIClientCreateWithBlock("Time Card Studio Time Stick telemetry" as CFString,&created) { notification in
                // Copy notification values while its borrowed memory is valid.
                let receivedAt = ProcessInfo.processInfo.systemUptime
                let removed: MIDIObjectRef? = notification.pointee.messageID == .msgObjectRemoved &&
                    notification.pointee.messageSize >= MemoryLayout<MIDIObjectAddRemoveNotification>.size
                    ? UnsafeRawPointer(notification).assumingMemoryBound(to:MIDIObjectAddRemoveNotification.self).pointee.child : nil
                Task { @MainActor in
                    Self.processReceivers.removeAll { $0.value == nil }
                    for receiver in Self.processReceivers {
                        if let removed { receiver.value?.objectRemoved(removed,receivedAt:receivedAt) }
                        receiver.value?.refreshConnection()
                    }
                }
            }
            guard status == noErr else {
                throw error("Could not create MIDI client (\(status)). Close and reopen Time Card Studio before retrying.")
            }
            Self.processClient = created
        }
        client = Self.processClient
        Self.processReceivers.append(WeakReceiver(self))
    }
    @MainActor func refreshConnection() {
        let endpoint = lock.withLock { observedSource }
        guard endpoint != 0 else { return }
        let present = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource)
            .contains { $0 == endpoint && physical($0) }
        if !present { connectionRemoved(endpoint: endpoint) }
    }
    @MainActor private func objectRemoved(_ object: MIDIObjectRef, receivedAt: TimeInterval) {
        let endpoint = lock.withLock { () -> MIDIEndpointRef in
            guard receivedAt >= observedSince, observedObjects.contains(object) else { return 0 }
            return observedSource
        }
        if endpoint != 0 { connectionRemoved(endpoint:endpoint) }
    }
    @MainActor private func connectionRemoved(endpoint: MIDIEndpointRef) {
        let removed = lock.withLock { () -> Bool in
            guard observedSource == endpoint else { return false }
            observedSource = 0
            observedObjects.removeAll()
            guard source != 0 || mayOwnActiveRun || mayOwnGNSS || shutdownError != nil else { return false }
            if (mayOwnActiveRun || mayOwnGNSS) && shutdownError == nil {
                shutdownError = "USB disconnected before timing or PPS/serial cleanup could be confirmed. The previous session's hardware state is unverified."
            }
            if mayOwnGNSS && gnssError == nil { gnssError = "USB disconnected before PPS/serial cleanup could be confirmed." }
            interruptionReason = "Time Stick disconnected. Reconnect it and check its controls before starting another run."
            return true
        }
        guard removed else { return }
        connectionIntent &+= 1
        cancelRAMLoad()
        _ = cancelRenewals(); _ = cancelGNSSRenewals(); _ = cancelAppServo()
        // Archive uncertainty before releasing this connection's ownership. This
        // is not a cleanup acknowledgment. A new Start still requires a fresh,
        // identity-matched idle reply from the newly connected device.
        disconnect()
        lock.withLock {
            mayOwnActiveRun=false; mayOwnGNSS=false; continuousRun=false; renewalGeneration=0
            detachedShutdownError=shutdownError
            shutdownError=nil; renewalError=nil; gnssError=nil
            firmwareDeviceInfo=nil; firmwareInfoArrival=nil; firmwarePending=nil; firmwareReply=nil
            ramPending=nil; ramReply=nil; ramAuthPending=nil; ramAuthReply=nil
        }
        refreshRunActivity()
    }
    @MainActor func sources() throws -> [[String: Any]] {
        try ensureClient()
        refreshConnection()
        return (0..<MIDIGetNumberOfSources()).compactMap { n in
            let endpoint = MIDIGetSource(n)
            guard physical(endpoint) else { return nil }
            var entity: MIDIEntityRef = 0, device: MIDIDeviceRef = 0
            MIDIEndpointGetEntity(endpoint, &entity)
            MIDIEntityGetDevice(entity, &device)
            return ["id":Int(uid(endpoint)), "name":property(endpoint,kMIDIPropertyDisplayName), "serial":property(device,"SerialNumber" as CFString)]
        }
    }
    @MainActor func connect(id: Int32) async throws {
        guard !connecting else { throw error("A connection is already in progress.") }
        connecting=true
        defer { connecting=false }
        connectionIntent &+= 1
        let intent=connectionIntent
        await closeSession(invalidateConnection:false)
        guard intent==connectionIntent else { throw error("Connection cancelled when the workspace closed.") }
        try openConnection(id:id)
    }
    @MainActor private func openConnection(id: Int32) throws {
        try ensureClient()
        let matches = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource).filter { uid($0)==id && physical($0) }
        guard matches.count == 1 else { throw error("Select one connected physical MIDI source.") }
        let endpoint = matches[0]
        var entity: MIDIEntityRef = 0, device: MIDIDeviceRef = 0
        _ = MIDIEndpointGetEntity(endpoint,&entity)
        if entity != 0 { _ = MIDIEntityGetDevice(entity,&device) }
        lock.lock(); epoch &+= 1; let generation = epoch
        journal = TimeStickMIDIJournal();gmJournal=TimeStickMIDIGMJournal();gmFramer=TimeStickMIDIGMFramer();lastGMSequence=nil; received=[]; lastSequence=nil; lastArrival=nil; total=0
        checkpointAt=0; checkpointFrames = -1; saveError=nil
        appServoSupported=nil;appServoRow=nil;appServoStatus=["state":"idle"];appServoRuns=[];appServoEvents=[];appServoEventsDropped=0;appServoRunConfigsDropped=0
        domainSupported=nil;domainUnconfirmed=false;exchangeRateHz=nil;exchangeRateSupported=nil;controlFramer=TimeStickMIDIControlFramer();control=nil;deviceProfile=nil;selectedProfile=nil;dualRoleNegotiated=false;roleGeneration=nil;commandProfile=1;controlArrival=nil;controlEvents=[];controlEventsDropped=0
        firmwareFramer=TimeStickFirmwareFramer();firmwareTransferID=nil;firmwareReply=nil;firmwarePending=nil;firmwareDeviceInfo=nil;firmwareInfoArrival=nil
        ramFramer=TimeStickRAMFramer();ramPending=nil;ramReply=nil;ramCancelled=false
        ramAuthFramer=TimeStickRAMAuthFramer();ramAuthPending=nil;ramAuthReply=nil
        gnssFramer=TimeStickGNSSFramer();gnssState=TimeStickGNSSState();gnssReply=nil;gnssSequence=0;gnssOperation=0;gnssProtocolVersion=6
        clockFramer=TimeStickClockFramer();clockReply=nil;clockSupported=false;clockPTMIdentifiedRun=nil
        commandNonce=UInt32.random(in: 1...UInt32.max);commandSequence=0;commandOperation=0;commandBusy=false;deviceMAC=nil
        continuousNegotiated=false;negotiationAttempted=false;continuousRun=false;renewalGeneration=0;renewalError=nil;interruptionReason=nil;detachedShutdownError=nil;lock.unlock()
        let status = MIDIInputPortCreateWithBlock(client,"Time Stick telemetry" as CFString,&input) { [weak self] list, _ in
            self?.receive(list,generation:generation)
        }
        guard status == noErr else { disconnect(); throw error("Could not open MIDI input: \(status)") }
        lock.lock(); source=endpoint; observedSource=endpoint
        observedObjects=Set([endpoint,entity,device].filter { $0 != 0 });observedSince=ProcessInfo.processInfo.systemUptime
        connectedName=property(endpoint,kMIDIPropertyDisplayName); lock.unlock()
        let connected = MIDIPortConnectSource(input,endpoint,nil)
        guard connected == noErr else { disconnect(); throw error("Could not connect MIDI input: \(connected)") }
        if MIDIEndpointGetEntity(endpoint,&entity) == noErr, MIDIEntityGetNumberOfDestinations(entity) == 1,
           MIDIOutputPortCreate(client,"Time Stick commands" as CFString,&output) == noErr {
            lock.lock(); destination=MIDIEntityGetDestination(entity,0);lock.unlock()
        }
    }
    @MainActor private func disconnect() {
        clockConnectionClosed()
        lock.lock(); epoch &+= 1; let oldSource=source; source=0; destination=0; commandBusy=false
        checkpoint(force: true)
        framer=TimeStickMIDIFramer();gmFramer=TimeStickMIDIGMFramer(); lastSequence=nil;lastGMSequence=nil; lastArrival=nil; lock.unlock()
        if input != 0 { if oldSource != 0 { MIDIPortDisconnectSource(input,oldSource) }; MIDIPortDispose(input); input=0 }
        if output != 0 { MIDIPortDispose(output); output=0 }
        refreshRunActivity()
        // Keep the process client alive through disconnect and backgrounding.
        // Input/output ports are closed above; no device connection is retained.
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>, generation: UInt64) {
        let callbackTime = TimeStickHostClock.now()
        lock.lock(); defer { lock.unlock() }
        guard generation == epoch, source != 0 else { return }
        var packet=UnsafeRawPointer(list).advanced(by:MemoryLayout<MIDIPacketList>.offset(of: \.packet)!).assumingMemoryBound(to:MIDIPacket.self)
        for _ in 0..<list.pointee.numPackets {
            let data=UnsafeRawPointer(packet).advanced(by:MemoryLayout<MIDIPacket>.offset(of: \.data)!).assumingMemoryBound(to:UInt8.self)
            let chunk = Array(UnsafeBufferPointer(start:data,count:Int(packet.pointee.length)))
            for (raw, stamp) in clockFramer.feed(chunk, timestamp: packet.pointee.timeStamp) {
                func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(raw[at+$1]) << (8*$1) } }
                if commandBusy, commandOperation == 8, word(0) == commandNonce, word(4) == commandSequence,
                   Array(raw[22..<28]) == deviceMAC, raw[29] == 127, raw[9] <= 5 {
                    clockReply = (raw, stamp, callbackTime)
                }
            }
            for packet in ramFramer.feed(chunk) {
                if let pending=ramPending, packet.operation==pending.operation, packet.request==pending.request, packet.owner==pending.owner { ramReply=packet }
            }
            for packet in ramAuthFramer.feed(chunk) {
                if let pending=ramAuthPending, packet.operation==pending.operation, packet.request==pending.request, packet.owner==pending.owner { ramAuthReply=packet }
            }
            for packet in firmwareFramer.feed(chunk) {
                if let pending=firmwarePending {
                    if packet.operation==pending.operation && packet.requestID==pending.requestID && packet.transferID==pending.transferID { firmwareReply=packet }
                } else if packet.operation==1 && packet.requestID==1 && packet.transferID==firmwareTransferID { firmwareReply=packet }
            }
            for packet in gnssFramer.feed(chunk) where packet.mac==deviceMAC && packet.version==gnssProtocolVersion {
                let now=ProcessInfo.processInfo.systemUptime
                if (packet.kind==0x41 || packet.kind==0x43 || packet.kind==0x44),packet.uint(0)==commandNonce,packet.sequence==gnssSequence,packet.raw[8]==gnssOperation {
                    gnssReply=packet
                    if packet.kind==0x43 {gnssState.receivePTM(packet,at:now)}
                    else if packet.kind==0x41 {
                        gnssState.receiveStatus(packet,at:now)
                        if packet.ioFault {gnssError="PPS or serial hardware reported a fault. Stop I/O before restarting."}
                        if packet.result==0 && !packet.ioActive && !packet.ioFault {mayOwnGNSS=false;gnssError=nil}
                    }
                } else if packet.kind==0x42 { gnssState.receiveData(packet,at:now) }
            }
            for ack in controlFramer.feed(chunk) where ack.nonce == commandNonce && ack.mac == deviceMAC && ack.sequence == commandSequence && ack.operation == commandOperation {
                // Role changes require an explicitly identified dual-role device. A successful
                // Start must acknowledge the exact requested profile. Identify/Stop can recover
                // the actual role after a lost Start ACK without starting another run.
                guard !dualRoleNegotiated || ack.dualRoleSupported else {continue}
                if let current=deviceProfile,current != ack.profile {
                    guard dualRoleNegotiated,ack.dualRoleSupported,
                          ack.operation==1 || ack.operation==3 || (ack.operation==2 && ack.result==0 && ack.profile==commandProfile) else {continue}
                }
                guard ack.operation != 2 || ack.result != 0 || ack.profile==commandProfile else {continue}
                deviceProfile=ack.profile
                if ack.result==0 {
                    dualRoleNegotiated=ack.dualRoleSupported
                    if selectedProfile==nil {selectedProfile=ack.profile==2 ? 2:1}
                    if dualRoleNegotiated {roleGeneration=ack.uint(16)}
                }
                recordControlEvent(ack, previous:control)
                control=ack;controlArrival=ProcessInfo.processInfo.systemUptime
                if ack.operation==5 && ack.result==0 {exchangeRateHz=Int(ack.uint(20,2));exchangeRateSupported=true}
                if ack.result == 0 && ack.bytes[31] == 0 && ack.bytes[30] == 1 {
                    mayOwnActiveRun=false; continuousRun=false; renewalGeneration=0; shutdownError=nil
                    if appServoStatus["generation"] != nil && appServoStatus["state"] as? String != "failed" {appServoStatus["state"]="stopped"}
                    // Re-read ownership on the main actor so an old Stop callback cannot
                    // release the screen lock belonging to a newer Start.
                    Task { @MainActor [weak self] in self?.refreshRunActivity() }
                }
            }
            for row in gmFramer.feed(chunk) {
                guard control == nil || row.bytes[11] == control?.bytes[28] else {continue}
                guard deviceProfile != 1,deviceProfile != 3,deviceProfile != 4,deviceMAC == nil || deviceMAC == row.mac else {continue}
                guard !dualRoleNegotiated || roleGeneration==nil || row.uint(12)==UInt64(roleGeneration!) else {continue}
                if let last=lastGMSequence {let delta=row.sequence &- last;guard delta>0 && delta<0x80000000 else {continue}}
                let now=ProcessInfo.processInfo.systemUptime
                lastGMSequence=row.sequence;lastArrival=now;deviceMAC=row.mac;gmJournal.receive(row,at:now);total+=1
            }
            for row in framer.feed(chunk) {
                guard control == nil || row.bytes[11] == control?.bytes[28] else {continue}
                guard deviceProfile != 2 else {continue}
                guard !dualRoleNegotiated || roleGeneration==nil || row.uint(12,4)==UInt64(roleGeneration!) else {continue}
                let mac = Array(row.bytes[4..<10])
                guard deviceMAC == nil || deviceMAC == mac else { continue }
                if let last=lastSequence {
                    let delta=row.sequence &- last
                    // Replayed or restarted sequence requires explicit reconnection.
                    guard delta>0 && delta<0x80000000 else { continue }
                }
                let now = ProcessInfo.processInfo.systemUptime
                lastSequence=row.sequence; lastArrival=now; deviceMAC=Array(row.bytes[4..<10])
                let priorCount=journal.uniqueCount
                journal.receive(row, at: now)
                if journal.uniqueCount>priorCount {appServoRow=row}
                total += 1; received.append(row.dictionary)
                if received.count>120 { received.removeFirst(received.count-120) }
            }
            packet=UnsafePointer(MIDIPacketNext(packet))
        }
    }
    // Called under lock. Periodic repeats still refresh live status, but cannot
    // evict the command transition or failure that explains a stopped run.
    private func recordControlEvent(_ ack: TimeStickMIDIControl, previous: TimeStickMIDIControl?) {
        if (ack.operation==7 || ack.operation==9) && ack.result==0 && ack.uint(12)==0 && ack.bytes[31]==1 {return}
        let receivedAt=ISO8601DateFormatter().string(from:Date())
        if let previous, previous.bytes.prefix(20)==ack.bytes.prefix(20),
           previous.bytes.suffix(10)==ack.bytes.suffix(10), !controlEvents.isEmpty {
            let index=controlEvents.count-1
            controlEvents[index]["lastReceivedAt"]=receivedAt
            controlEvents[index]["repeatedAcknowledgments"]=min(1_000_000_000,(controlEvents[index]["repeatedAcknowledgments"] as? Int ?? 0)+1)
            controlEvents[index]["lastRemainingSeconds"]=ack.operation==5 ? 0 : Int(ack.uint(20,2))
            return
        }
        var event=ack.dictionary
        event["receivedAt"]=receivedAt;event["lastReceivedAt"]=receivedAt
        event["repeatedAcknowledgments"]=0;event["lastRemainingSeconds"]=ack.operation==5 ? 0 : Int(ack.uint(20,2))
        if ack.operation==2 && ack.result==0 && !controlEvents.contains(where:{$0["firstAcceptedStart"] as? Bool == true}) {
            event["firstAcceptedStart"]=true
        }
        if (ack.result != 0 || ack.uint(12) != 0) && !controlEvents.contains(where:{$0["firstControlFailure"] as? Bool == true}) {
            event["firstControlFailure"]=true
        }
        controlEvents.append(event)
        if controlEvents.count>240 {
            let index=controlEvents.firstIndex { $0["firstAcceptedStart"] as? Bool != true && $0["firstControlFailure"] as? Bool != true }!
            controlEvents.remove(at:index);controlEventsDropped+=1
        }
    }
    private static func failureDetail(_ error: Error) -> String { String(error.localizedDescription.prefix(768)) }
    private static func stopFailure(_ error: Error) -> String {
        "Stop could not be confirmed: \(failureDetail(error)) Hardware cleanup remains unverified. Reconnect and check its status before starting again."
    }
    func snapshot() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let age=lastArrival.map { max(0,now-$0) }
        checkpoint(force: false)
        var d: [String: Any] = ["connected":source != 0,"receiving":source != 0 && age != nil && age!<2,
          "frames":total,"records":received,"transport":"USB MIDI telemetry","commandsSupported":false]
        if let connectedName { d["sourceName"]=connectedName }; if let age { d["ageSeconds"]=age }
        d.merge(journal.metadata(now: now)) { _, new in new }
        d["exchanges"] = journal.recentExchanges(limit:600)
        if deviceProfile==2 || lastGMSequence != nil {d["grandmaster"]=gmJournal.summary(now:now)}
        d["gnss"] = gnssState.snapshot(now:now,mayOwnRX:mayOwnGNSS,error:gnssError)
        d["commandPortAvailable"] = destination != 0
        d["commandsSupported"] = destination != 0 && control != nil
        d["commandBusy"] = commandBusy
        d["mayOwnActiveRun"] = mayOwnActiveRun
        d["continuousNegotiated"] = continuousNegotiated
        d["continuousRun"] = continuousRun
        if let renewalError { d["renewalError"] = renewalError }
        if let shutdownError { d["shutdownError"] = shutdownError }
        if let interruptionReason { d["interruptionReason"] = interruptionReason }
        if let control { d["control"] = control.dictionary }
        d["controlEvents"] = Array(controlEvents.suffix(120))
        d["appServo"]=appServoSnapshot();d["appServoRuns"]=appServoRuns
        if let domainSupported {d["domainSupported"]=domainSupported}
        if let exchangeRateHz {d["exchangeRateHz"]=exchangeRateHz}
        if let exchangeRateSupported {d["exchangeRateSupported"]=exchangeRateSupported}
        if let selected=selectedProfile ?? deviceProfile {d["selectedRole"]=selected==2 ? "grandmaster":"follower"}
        if let controlArrival { d["controlAgeSeconds"] = max(0,now-controlArrival) }
        d["reportAvailable"] = total > 0 || FileManager.default.fileExists(atPath: reportURL.path)
        if let saveError { d["saveError"] = saveError }
        return d
    }
    // Caller holds the lock. Keep at most one queued snapshot while the writer
    // saves another; serialization and atomic file I/O never block MIDI delivery.
    private func checkpoint(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let interval: TimeInterval = continuousRun ? 30 : 2
        guard total > 0, force || ((total != checkpointFrames || control?.sequence != checkpointControl) && now-checkpointAt >= interval) else { return }
        var value = journal.report(frames: total, connected: source != 0, source: connectedName, now: now)
        if dualRoleNegotiated || deviceProfile==2 || lastGMSequence != nil {
            value["firmwareRole"]=dualRoleNegotiated ? "DualRole":"HardwareGM"
            let retention=dualRoleNegotiated ? 6000:12000
            let grandmasterRecords=gmJournal.snapshots(limit:retention)
            var grandmaster=gmJournal.summary(now:now,limit:0)
            // Report omissions include export trimming as well as ring eviction.
            // Live summaries still describe the larger in-memory journal.
            grandmaster["droppedSnapshots"]=gmJournal.total-grandmasterRecords.count
            value["grandmaster"]=grandmaster
            value["grandmasterRecords"]=grandmasterRecords;value["uniqueGrandmasterSnapshots"]=gmJournal.total
            if dualRoleNegotiated {
                let samples=journal.recentExchanges(limit:6000)
                value["samples"]=samples;value["retainedRecordLimitPerRole"]=6000
                value["droppedExchanges"]=journal.uniqueCount-samples.count
            }
            value["referenceTimestampProvenance"]="Grandmaster records contain local MAC T1/T4. Follower samples contain local MAC T2/T3 and peer-reported T1/T4. Records retain their run generation."
            value["timeAxis"]="Host monotonic receipt of role-specific observations, not Ethernet packet arrival time"
        }
        value["appServo"]=appServoSnapshot();value["appServoRuns"]=appServoRuns;value["appServoEvents"]=appServoEvents
        value["droppedAppServoEvents"]=appServoEventsDropped;value["droppedAppServoRunConfigs"]=appServoRunConfigsDropped
        value["controlEvents"] = controlEvents
        if let domainSupported {value["domainSupported"]=domainSupported}
        if let exchangeRateHz {value["exchangeRateHz"]=exchangeRateHz}
        if let exchangeRateSupported {value["exchangeRateSupported"]=exchangeRateSupported}
        value["droppedControlEvents"] = controlEventsDropped
        value["commandsSupported"] = control != nil
        value["continuousRun"] = continuousRun
        if let interruptionReason { value["interruptionReason"] = interruptionReason }
        if let renewalError { value["renewalError"] = renewalError }
        value["checkpointIntervalSeconds"] = interval
        if let failure=shutdownError ?? detachedShutdownError { value["shutdownError"] = failure }
        if let control { value["lastDeviceControlStatus"] = control.dictionary }
        checkpointAt=now;checkpointFrames=total;checkpointControl=control?.sequence
        pendingReport=PendingReport(value:value,session:journal.id)
        guard !writerActive else { return }
        writerActive=true
        writer.async { [weak self] in self?.writePendingReports() }
    }
    private func writePendingReports() {
        while true {
            let next: PendingReport? = lock.withLock {
                let next=pendingReport;pendingReport=nil
                if next == nil { writerActive=false }
                return next
            }
            guard let next else { return }
            do {
                let data=try JSONSerialization.data(withJSONObject:next.value,options:[.sortedKeys])
                try runStore.save(data)
                try FileManager.default.createDirectory(at:reportURL.deletingLastPathComponent(),withIntermediateDirectories:true)
                try data.write(to:reportURL,options:.atomic)
                reportWriteError=nil
                lock.withLock { if journal.id==next.session { saveError=nil } }
            } catch {
                let failure="Run report could not be saved: \(error.localizedDescription)"
                reportWriteError=failure
                lock.withLock {
                    if journal.id==next.session { saveError=failure }
                }
            }
        }
    }
    private func flushReports() async {
        await withCheckedContinuation { continuation in writer.async { continuation.resume() } }
    }
    // Share one writer with MIDI reports so archive pruning and atomic replacement never race.
    func archiveExternalReport(_ report: [String: Any]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.async {
                do {
                    let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                    try self.runStore.save(data); continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    func savedRuns() throws -> [[String: Any]] {
        lock.lock(); checkpoint(force:true); lock.unlock()
        return try writer.sync { try runStore.list() }
    }
    func savedRun(id: String) throws -> [String: Any] { try writer.sync { try runStore.read(id:id) } }
    func exportRun() throws -> [String: Any] {
        lock.lock(); checkpoint(force: true); lock.unlock()
        // Complete queued saves before reading. The writer never holds this queue while waiting on us.
        let data = try writer.sync {
            if let reportWriteError { throw error(reportWriteError) }
            return try Data(contentsOf: reportURL)
        }
        guard let json = String(data: data, encoding: .utf8) else { throw error("Saved MIDI report is unreadable.") }
        return ["fileName": "timestick-midi-run.json", "json": json]
    }
    // A single native shutdown owns the input/output ports until Stop has replied or timed out.
    // This also covers a Start whose acknowledgment was lost. Firmware expiry is the fallback.
    @MainActor func closeSession(invalidateConnection: Bool = true) async {
        if invalidateConnection { connectionIntent &+= 1; cancelRAMLoad() }
        if let task=closingTask { await task.value; return }
        let renewal=cancelRenewals(), gnssRenewal=cancelGNSSRenewals(), appServo=cancelAppServo()
        let task=Task { @MainActor in
            let session = self.lock.withLock { self.epoch }
            await renewal?.value;await gnssRenewal?.value;await appServo?.value
            for _ in 0..<70 {
                if !self.lock.withLock({ self.commandBusy }) { break }
                try? await Task.sleep(nanoseconds:50_000_000)
            }
            if self.lock.withLock({ self.mayOwnGNSS && self.source != 0 }) {
                do { _ = try await self.sendGNSS(operation:3) }
                catch { self.lock.withLock { if self.epoch == session { self.gnssError="PPS/serial Stop could not be confirmed. Its 15-second session timeout requires responsive firmware." } } }
            }
            if self.lock.withLock({ self.mayOwnActiveRun && self.source != 0 }) {
                do {
                    let reply=try await self.sendCommand(operation:3)
                    guard reply["nominalAndBuffersRestored"] as? Bool == true,
                          reply["armed"] as? Bool == false else {
                        throw self.error("The device did not confirm Stop cleanup.")
                    }
                } catch {
                    self.lock.withLock {
                        if self.epoch == session { self.shutdownError=Self.stopFailure(error) }
                    }
                }
            }
            if self.lock.withLock({ self.epoch == session }) { self.disconnect() }
            // A subsequent connection must not coalesce away the previous run's final report.
            await self.flushReports()
        }
        closingTask=task
        await task.value
        closingTask=nil
    }
    @MainActor private func cancelRenewals() -> Task<Void, Never>? {
        let task=renewalTask;renewalTask=nil;task?.cancel();return task
    }
    @MainActor private func startRenewals(generation: UInt32, session: UInt64) {
        precondition(renewalTask == nil)
        renewalTask=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:3_000_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.closingTask == nil,
                      self.lock.withLock({ self.epoch==session && self.continuousRun && self.mayOwnActiveRun && self.renewalGeneration==generation }) else { return }
                do {
                    // UI commands and the read-only firmware query share the same command lane.
                    try await self.waitForCommandLane()
                    guard !Task.isCancelled, self.closingTask == nil else { return }
                    _ = try await self.sendCommand(operation:4, extended:true, generation:generation)
                } catch {
                    guard !Task.isCancelled, self.closingTask == nil,
                          self.lock.withLock({ self.epoch==session }) else { return }
                    self.lock.withLock { self.renewalError="PTP keep-alive failed: \(Self.failureDetail(error)) Stop was requested." }
                    do { _ = try await self.sendCommand(operation:3) }
                    catch { self.lock.withLock { self.shutdownError=Self.stopFailure(error) } }
                    self.lock.withLock { self.checkpoint(force:true) }
                    return
                }
            }
        }
    }
    @MainActor private func waitForCommandLane() async throws {
        for _ in 0..<80 {
            if !lock.withLock({ commandBusy }) { return }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        throw error("Wait for the current USB command acknowledgment.")
    }
    @MainActor func command(operation: Int) async throws -> [String: Any] {
        guard (1...3).contains(operation), closingTask == nil, !connecting else { throw error("Finishing the previous USB operation. Please wait.") }
        let intent=connectionIntent
        if operation==3 {
            await cancelAppServo()?.value
            await cancelRenewals()?.value
            await cancelGNSSRenewals()?.value
        }
        try await waitForCommandLane()
        guard intent==connectionIntent, closingTask == nil else { throw error("Command cancelled when the workspace closed.") }
        if operation==3 && lock.withLock({mayOwnGNSS}) {
            do {_ = try await sendGNSS(operation:3)}
            catch {lock.withLock {gnssError="PPS/serial Stop was not confirmed. Continuing with PTP Stop; the I/O timeout requires responsive firmware."}}
        }
        guard intent==connectionIntent, closingTask == nil else { throw error("Command cancelled when the workspace closed.") }
        if operation==1 {
            let legacy=try await sendCommand(operation:1)
            guard intent==connectionIntent, closingTask == nil else { throw error("Command cancelled when the workspace closed.") }
            let probe=lock.withLock { () -> Bool in
                guard !negotiationAttempted else { return false }
                negotiationAttempted=true;return true
            }
            guard probe else { return legacy }
            do {
                let extended=try await sendCommand(operation:1,extended:true,waitTicks:20)
                guard extended["continuousSupported"] as? Bool == true else { throw error("Continuous PTP was not advertised.") }
                guard intent==connectionIntent, closingTask == nil else { throw error("Command cancelled when the workspace closed.") }
                lock.withLock { continuousNegotiated=true }
                return extended
            } catch {
                // Older firmware ignores reserved flags. A fresh legacy Identify restores
                // the matched sequence/status after that harmless capability timeout.
                guard intent==connectionIntent, closingTask == nil else { throw error }
                return try await sendCommand(operation:1)
            }
        }
        let useContinuous=operation==2 && lock.withLock { continuousNegotiated }
        let reply: [String:Any]
        do { reply=try await sendCommand(operation:operation,extended:useContinuous) }
        catch {
            if operation==3 { lock.withLock { shutdownError=Self.stopFailure(error);checkpoint(force:true) } }
            throw error
        }
        if operation==2, useContinuous {
            guard let generation=reply["generation"] as? UInt32, generation != 0,
                  reply["continuousSupported"] as? Bool == true, reply["armed"] as? Bool == true else {
                throw error("The device did not confirm a continuous run. Stop and check its status.")
            }
            lock.withLock { renewalGeneration=generation }
            if intent==connectionIntent, closingTask == nil {
                await cancelRenewals()?.value
                if intent==connectionIntent, closingTask == nil {
                    startRenewals(generation:generation,session:lock.withLock { epoch })
                }
            }
        }
        if operation==2,reply["profile"] as? String=="AppServo",let generation=reply["generation"] as? UInt32,
           intent==connectionIntent,closingTask==nil {
            await cancelAppServo()?.value
            startAppServo(generation:generation,session:lock.withLock {epoch})
        }
        if operation==3 { lock.withLock { appServoStatus["state"]="stopped";checkpoint(force:true) } }
        return reply
    }
    /// Query=256, domains=0...255. Changing domain requires confirmed idle hardware.
    @MainActor func domain(_ value: Int) async throws -> [String:Any] {
        guard (0...256).contains(value),closingTask==nil,!connecting else {throw error("Enter a PTP domain from 0 to 255 while stopped.")}
        let intent=connectionIntent
        try await waitForCommandLane()
        guard intent==connectionIntent,closingTask==nil else {throw error("Domain command cancelled when the workspace closed.")}
        do {
            let reply=try await sendCommand(operation:11,rate:UInt16(value),waitTicks:20)
            guard reply["domainSupported"] as? Bool == true, let actual=reply["domain"] as? Int,
                  value==256 || actual==value else {throw error("The device did not confirm the requested PTP domain. Check the domain before starting.")}
            lock.withLock {domainSupported=true;domainUnconfirmed=false}
        } catch let failure as NSError {
            guard value==256,failure.domain=="TimeStickMIDI",failure.code==11,
                  intent==connectionIntent,closingTask==nil else {throw failure}
            _ = try await sendCommand(operation:1)
            lock.withLock {domainSupported=false}
        }
        return snapshot()
    }
    /// 0 discovers the bounded rate extension. Only an acknowledged value is exposed.
    @MainActor func rate(_ hz: Int) async throws -> [String:Any] {
        guard [0,1,2,4].contains(hz),closingTask==nil,!connecting else {throw error("Select 1, 2 or 4 exchanges per second while stopped.")}
        let intent=connectionIntent
        try await waitForCommandLane()
        guard intent==connectionIntent,closingTask==nil else {throw error("Rate command cancelled when the workspace closed.")}
        do {
            let reply=try await sendCommand(operation:5,rate:UInt16(hz),waitTicks:20)
            guard let actual=reply["exchangeRateHz"] as? Int,hz==0 || actual==hz else {
                lock.withLock {exchangeRateHz=nil}
                throw error("The device did not confirm the requested PTP rate.")
            }
        } catch let failure as NSError {
            guard hz==0,failure.domain=="TimeStickMIDI",failure.code==5,
                  intent==connectionIntent,closingTask==nil else {throw failure}
            // Legacy firmware ignores op 5. A matched Identify restores fresh control status.
            _ = try await sendCommand(operation:1)
            lock.withLock {exchangeRateSupported=false;exchangeRateHz=nil}
        }
        return snapshot()
    }
    /// Changes only the next Start intent. Firmware role changes only on an accepted Start.
    @MainActor func selectRole(_ role: String) throws -> [String:Any] {
        guard role=="follower" || role=="grandmaster",closingTask==nil,!connecting else {throw error("Select a supported role while the device is idle.")}
        try lock.withLock {
            guard source != 0,destination != 0,!commandBusy,!mayOwnActiveRun,!mayOwnGNSS,shutdownError==nil,
                  dualRoleNegotiated,let control,control.dualRoleSupported,control.result==0,control.uint(12)==0,
                  control.bytes[31]==0,control.bytes[30]==1,
                  let arrival=controlArrival,ProcessInfo.processInfo.systemUptime-arrival<2,
                  let telemetry=lastArrival,ProcessInfo.processInfo.systemUptime-telemetry<2 else {
                throw error("Refresh controls and confirm the dual-role Time Stick is idle before selecting its next role.")
            }
            selectedProfile=role=="grandmaster" ? 2:1
        }
        return snapshot()
    }
    // Caller holds the receiver lock.
    private func appServoSnapshot() -> [String:Any] {
        var value=appServoStatus
        value["config"]=appServoConfig.dictionary
        value["availability"]=appServoSupported.map {$0 ? "available":"unsupported"} ?? "unchecked"
        value["watchdogSeconds"]=2
        value["synchronizationLockVerified"]=false
        return value
    }
    /// An empty options object probes support. A complete configuration is saved while idle.
    @MainActor func configureAppServo(_ options: [String:Any]) async throws -> [String:Any] {
        guard closingTask==nil,!connecting else {throw error("Wait for the USB connection before configuring the servo.")}
        let proposed=options.isEmpty ? nil : try TimeStickAppServoConfig.parse(options)
        let intent=connectionIntent
        try await waitForCommandLane()
        guard intent==connectionIntent,closingTask==nil else {throw error("Servo configuration cancelled when the workspace closed.")}
        try lock.withLock {
            guard source != 0,!mayOwnActiveRun,!mayOwnGNSS,let control,control.result==0,
                  control.uint(12)==0,control.bytes[31]==0,control.bytes[30]==1,
                  let arrival=controlArrival,ProcessInfo.processInfo.systemUptime-arrival<2,
                  let telemetry=lastArrival,ProcessInfo.processInfo.systemUptime-telemetry<2 else {throw error("Refresh controls and confirm cleanup before configuring the servo.")}
        }
        if lock.withLock({appServoSupported==nil}) {
            do {
                let reply=try await sendCommand(operation:6,waitTicks:15)
                guard reply["appServoSupported"] as? Bool==true else {throw error("App servo support was not confirmed.")}
                lock.withLock {appServoSupported=true}
            } catch let failure as NSError {
                guard failure.domain=="TimeStickMIDI",failure.code==6,intent==connectionIntent,closingTask==nil else {throw failure}
                _ = try await sendCommand(operation:1)
                lock.withLock {appServoSupported=false}
            }
        }
        if let proposed {
            guard lock.withLock({appServoSupported==true}) else {throw error("Load timing firmware with app servo support before applying these settings.")}
            let data=try JSONEncoder().encode(proposed)
            lock.withLock {appServoConfig=proposed}
            UserDefaults.standard.set(data,forKey:"TimeStickAppServo.v1")
        }
        return snapshot()
    }
    @MainActor private func cancelAppServo() -> Task<Void,Never>? {
        let task=appServoTask;appServoTask=nil;task?.cancel();return task
    }
    @MainActor private func startAppServo(generation: UInt32,session: UInt64) {
        let config=lock.withLock {() -> TimeStickAppServoConfig in
            appServoStatus=["state":"waiting","generation":generation,"config":appServoConfig.dictionary,"acknowledgedCorrections":0]
            appServoRuns.append(["generation":generation,"config":appServoConfig.dictionary,
                "recordsLock":true,"startedAt":ISO8601DateFormatter().string(from:Date())])
            if appServoRuns.count>240 {appServoRuns.removeFirst();appServoRunConfigsDropped+=1}
            return appServoConfig
        }
        appServoTask=Task { @MainActor [weak self] in
            guard let self else {return}
            do {
                var engine=try TimeStickAppServo(config:config)
                var origin:UInt64?,lastToken:UInt32?,acknowledged=0
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds:20_000_000)
                    guard !Task.isCancelled,self.closingTask==nil else {return}
                    let active=self.lock.withLock {self.epoch==session && self.mayOwnActiveRun && self.deviceProfile==3 && self.control?.uint(16)==generation}
                    guard active else {self.lock.withLock {if self.epoch==session {self.appServoStatus["state"]="stopped"}};return}
                    let sample:(TimeStickMIDITelemetry,TimeInterval)?=self.lock.withLock {
                        guard !self.commandBusy,let row=self.appServoRow,row.uint(12,4)==UInt64(generation),
                              let received=self.journal.lastMeasurement,ProcessInfo.processInfo.systemUptime-received<1,
                              let relativeSeconds=self.journal.lastRelativeSeconds else {return nil}
                        return (row,relativeSeconds)
                    }
                    guard let (row,relativeSeconds)=sample else {continue}
                    let token=UInt32(row.uint(26,4))
                    guard token != lastToken else {continue}
                    lastToken=token
                    origin=origin ?? row.uint(50,6)
                    let time=Double(Int64(row.uint(50,6))-Int64(origin!))+Double(row.uint(56,4))/1e9
                    var proposal=engine
                    let interval=self.lock.withLock {1/Double(self.exchangeRateHz ?? 1)}
                    let ppb=try proposal.propose(time:time,offset:Double(row.signed(70,8))/131072,initialInterval:interval)
                    let reply:[String:Any]
                    do {reply=try await self.sendCommand(operation:7,generation:generation,waitTicks:15,correction:ppb,sampleToken:token)}
                    catch let failure as NSError where failure.domain=="TimeStickServoStale" {continue}
                    // Retain an acknowledgment even when Stop is waiting for this command.
                    // Cancellation prevents the next correction, not its audit record.
                    guard self.lock.withLock({self.epoch==session}) else {return}
                    guard let applied=reply["acknowledgedCorrectionPPB"] as? Int32,let addend=reply["addend"] as? UInt32,
                          let delay=reply["applicationDelayNs"] as? UInt32 else {throw self.error("Incomplete app servo acknowledgment.")}
                    try proposal.acknowledge(ppb:applied,addend:addend,applicationDelayNs:delay)
                    engine=proposal;acknowledged+=1
                    self.lock.withLock {
                        let withinThreshold=engine.goodSamples>=config.lockSamples
                        if withinThreshold,let index=self.appServoRuns.indices.last,
                           self.appServoRuns[index]["generation"] as? UInt32==generation,
                           self.appServoRuns[index]["firstLockSeconds"]==nil {
                            self.appServoRuns[index]["firstLockSeconds"]=relativeSeconds
                        }
                        self.appServoStatus=["state":"running","generation":generation,"config":config.dictionary,
                            "acknowledgedCorrections":acknowledged,"correctionPpb":applied,
                            "withinThreshold":withinThreshold,"consecutiveWithinThreshold":engine.goodSamples]
                        self.appServoEvents.append(["generation":generation,"syncSequence":row.uint(26,2),"delaySequence":row.uint(28,2),
                            "t3":row.stamp(50),"requestedPpb":ppb,"acknowledgedPpb":applied,"addend":addend,
                            "applicationDelayNs":delay,"offsetNanoseconds":Double(row.signed(70,8))/131072,"commandSequence":reply["sequence"]!])
                        if self.appServoEvents.count>12000 {self.appServoEvents.removeFirst();self.appServoEventsDropped+=1}
                    }
                    if Task.isCancelled || self.closingTask != nil {return}
                }
            } catch {
                guard !Task.isCancelled,self.closingTask==nil,self.lock.withLock({self.epoch==session}) else {return}
                self.lock.withLock {self.appServoStatus["state"]="failed";self.appServoStatus["error"]=Self.failureDetail(error)}
                await self.cancelRenewals()?.value
                do {try await self.waitForCommandLane();_ = try await self.sendCommand(operation:3)}
                catch {self.lock.withLock {self.shutdownError=Self.stopFailure(error)}}
                self.lock.withLock {self.checkpoint(force:true)}
            }
        }
    }
    @MainActor private func cancelGNSSRenewals() -> Task<Void,Never>? {
        let task=gnssRenewalTask;gnssRenewalTask=nil;task?.cancel();return task
    }
    @MainActor private func startGNSSRenewals(generation:UInt32,session:UInt64) {
        precondition(gnssRenewalTask==nil)
        gnssRenewalTask=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let ppsMode = self?.lock.withLock { () -> UInt8 in
                    guard let status = self?.gnssState.status, status.version == 6 else { return 0 }
                    return status.raw[48]
                } ?? 0
                // Read input edges frequently. Refresh output before the UI's three-second freshness limit.
                let interval: UInt64
                switch ppsMode {
                case 1: interval = 350_000_000
                case 2: interval = 1_000_000_000
                default: interval = 3_000_000_000
                }
                do { try await Task.sleep(nanoseconds: interval) } catch { return }
                guard let self,!Task.isCancelled,self.closingTask==nil,
                      self.lock.withLock({self.epoch==session && self.mayOwnGNSS && self.gnssState.status?.generation==generation}) else {return}
                do {
                    try await self.waitForCommandLane()
                    guard !Task.isCancelled,self.closingTask==nil else {return}
                    _ = try await self.sendGNSS(operation:4,value:generation)
                } catch {
                    guard !Task.isCancelled,self.closingTask==nil,self.lock.withLock({self.epoch==session}) else {return}
                    self.lock.withLock {self.gnssError="PPS/serial keep-alive was not acknowledged. Stopping I/O."}
                    do {_ = try await self.sendGNSS(operation:3)}
                    catch {self.lock.withLock {self.gnssError="PPS/serial Stop was not confirmed. Its 15-second session timeout requires responsive firmware."}}
                    return
                }
            }
        }
    }
    @MainActor func gnssCommand(operation:String,baudRate:Int?,options:[String:Any]=[:]) async throws -> [String:Any] {
        let operations:[String:UInt8]=["identify":1,"start":2,"stop":3,"pps":5,"startTX":6,"write":7,"ptm":8]
        guard let op=operations[operation],closingTask==nil,!connecting else {throw error("Wait for the USB connection before using PPS or serial controls.")}
        let appServoRunning=lock.withLock {mayOwnActiveRun && deviceProfile==3}
        guard !appServoRunning || ([1,3,5].contains(op) && lock.withLock({gnssProtocolVersion==6})) else {
            throw error("Stop the app servo before changing serial or legacy I/O controls.")
        }
        let intent=connectionIntent,session=lock.withLock {epoch}
        var value:UInt32=0,tx:[UInt8]=[]
        let acknowledge=options["headerOutputAcknowledged"] as? Bool == true
        if op==2 || op==6 {guard let baud=baudRate.flatMap(UInt32.init(exactly:)),TimeStickGNSSPacket.baudRates.contains(baud) else {throw error("Select a supported serial baud rate.")};value=baud}
        if op==5 {
            guard let mode=options["mode"] as? String,let m=["off":0,"input":1,"output":2][mode],
                  let connector=options["connector"] as? String,["gnss-header","ufl"].contains(connector),
                  let polarity=TimeStickGNSSOptions.integer(options["polarity"]),(0...1).contains(polarity) else {throw error("Select the PPS direction, connector and polarity.")}
            value=m==0 ? 0:UInt32(m|(connector=="ufl" ? 4:0)|(polarity<<3))
        }
        if op==7 {
            guard let hex=options["hex"] as? String else {throw error("Enter hexadecimal serial bytes.")}
            let text=hex.filter{!$0.isWhitespace}
            guard text.count>=2,text.count<=8,text.count%2==0,text.utf8.allSatisfy({(48...57).contains($0)||(65...70).contains($0)||(97...102).contains($0)}) else {throw error("Send one to four bytes as hexadecimal pairs.")}
            let chars=Array(text);tx=stride(from:0,to:chars.count,by:2).map{UInt8(String(chars[$0..<$0+2]),radix:16)!}
        }
        if [2,3,5,6].contains(op) {await cancelGNSSRenewals()?.value}
        try await waitForCommandLane()
        guard intent==connectionIntent,closingTask==nil else {throw error("I/O request cancelled when the workspace closed.")}
        var failure:Error?
        do {
            if op==1 && lock.withLock({gnssState.status==nil && !mayOwnGNSS}) {
                lock.withLock {gnssProtocolVersion=6}
                do {_ = try await sendGNSS(operation:1)}
                catch {
                    let e=error as NSError
                    guard !appServoRunning,e.domain=="TimeStickGNSS",e.code==408 else {throw error}
                    lock.withLock {gnssProtocolVersion=5}
                    _ = try await sendGNSS(operation:1)
                }
            } else {
                // Idle status is a snapshot, not a permanent lease. Recheck before
                // changing hardware instead of leaving Start disabled after 3 s.
                if [2,5,6,7].contains(op),lock.withLock({
                    gnssState.availability=="available" && (gnssState.statusArrival.map {ProcessInfo.processInfo.systemUptime-$0>=3} ?? true)
                }) {_ = try await sendGNSS(operation:1)}
                _ = try await sendGNSS(operation:op,value:value,tx:tx,headerOutputAcknowledged:acknowledge)
            }
        } catch {
            let e=error as NSError
            if op==1,e.domain=="TimeStickGNSS",e.code==408,intent==connectionIntent,closingTask==nil,
               lock.withLock({source != 0 && epoch==session}) {lock.withLock{gnssState.unsupported()}}
            else {failure=error}
        }
        if [2,5,6].contains(op),intent==connectionIntent,closingTask==nil,
           let generation=lock.withLock({() -> UInt32? in
               guard mayOwnGNSS,let status=gnssState.status,status.ioActive,!status.ioFault else {return nil}
               return status.generation
           }) {startGNSSRenewals(generation:generation,session:session)}
        refreshRunActivity()
        if let failure {throw failure}
        return lock.withLock {gnssState.snapshot(now:ProcessInfo.processInfo.systemUptime,mayOwnRX:mayOwnGNSS,error:gnssError)}
    }
    @MainActor private func sendGNSS(operation:UInt8,value:UInt32=0,tx:[UInt8]=[],headerOutputAcknowledged:Bool=false) async throws -> TimeStickGNSSPacket {
        let request:([UInt8],UInt64,UInt32,MIDIEndpointRef,Bool)=try lock.withLock {
            let now=ProcessInfo.processInfo.systemUptime
            guard source != 0,destination != 0,let mac=deviceMAC,let arrival=lastArrival,now-arrival<2,!commandBusy else {throw error("Wait for a fresh Time Stick connection and the current USB command.")}
            if operation>=5 {guard gnssProtocolVersion==6,gnssState.status?.raw[78]==31 else {throw error("Load the updated firmware and check I/O support to use this control.")}}
            if [2,5,6,7].contains(operation) {
                guard gnssState.availability=="available",let status=gnssState.status,!status.ioFault,
                      let arrival=gnssState.statusArrival,now-arrival<3 else {throw error("Check I/O support and confirm a fresh status first.")}
                if operation==2 || operation==6 {guard status.raw[10]==0 else {throw error("Stop PPS and serial before changing serial direction.")}}
                if operation==7 {guard status.raw[10]==3,mayOwnGNSS else {throw error("Start serial transmit before sending bytes.")}}
            }
            if operation==4 {guard mayOwnGNSS,let status=gnssState.status,status.ioActive,!status.ioFault,status.generation==value else {throw error("The PPS/serial session is no longer active.")}}
            guard gnssSequence<UInt32.max,let bytes=TimeStickGNSSPacket.command(nonce:commandNonce,sequence:gnssSequence+1,operation:operation,value:value,mac:mac,version:gnssProtocolVersion,tx:tx,headerOutputAcknowledged:headerOutputAcknowledged) else {throw error("Invalid I/O command. TX requires acknowledgement of the shared header output direction.")}
            gnssSequence+=1;gnssOperation=operation;gnssReply=nil;commandBusy=true
            if [2,5,6].contains(operation) {mayOwnGNSS=true;gnssError=nil}
            let sharesServoLane=mayOwnActiveRun && deviceProfile==3 && [1,3,4,5].contains(operation)
            return(bytes,epoch,gnssSequence,destination,sharesServoLane)
        }
        refreshRunActivity()
        defer {lock.withLock {if epoch==request.1 {commandBusy=false}};refreshRunActivity()}
        guard transmit(output,request.3,request.0)==noErr else {throw error("I/O command submission failed; Stop I/O before retrying an uncertain output.")}
        // Bound PPS occupancy of the shared command lane while the device expects servo corrections.
        let waitTicks=request.4 ? 15 : operation==9 ? 6 : operation==1 ? 20 : 60
        let retryTick=request.4 ? 6 : 29
        for tick in 0..<waitTicks {
            await Self.acknowledgeTick()
            let reply:TimeStickGNSSPacket?=try lock.withLock {
                guard epoch==request.1,source != 0 else {throw error("I/O USB connection closed; device state is unknown.")}
                guard let reply=gnssReply,reply.sequence==request.2,reply.raw[8]==operation else {return nil};return reply
            }
            if let reply {
                if operation==1,reply.kind==0x41,reply.raw[11]==0,reply.result==2 {return reply}
                guard reply.result==0 else {throw error(reply.result==3 ? "I/O request is busy or conflicts with the shared GNSS header PPS/serial direction." : "I/O command rejected (status \(reply.result)).")}
                if operation==8 {guard reply.kind==0x43 else {throw error("PTM snapshot was not returned.")};return reply}
                if operation==9 {guard reply.kind==0x44 else {throw error("PTM capture was not returned.")};return reply}
                if operation==2 || operation==6 {guard reply.raw[10]==(operation==2 ? 1:3),reply.uint(12)==value,reply.generation != 0 else {throw error("Serial configuration was not confirmed.")}}
                if operation==4 {guard reply.ioActive,reply.generation==value else {throw error("I/O lease renewal was not confirmed.")}}
                if operation==5 {guard reply.matchesPPS(value) else {throw error("PPS configuration readback did not match.")}}
                if operation==7 {guard reply.raw[10]==3,Int(reply.raw[76])<=tx.count else {throw error("Serial FIFO acceptance was not confirmed.")}}
                if operation==3 {guard reply.raw[10]==0,!reply.ioActive,!reply.ioFault else {throw error("PPS/serial cleanup was not confirmed.")}}
                return reply
            }
            // An exact duplicate has the same sequence and bytes. Firmware does not
            // transmit again, even if the first TX receipt was lost.
            if (operation==4 || operation==7) && tick==retryTick {guard transmit(output,request.3,request.0)==noErr else {throw error("I/O receipt retry failed.")}}
        }
        let timeout = operation == 9
            ? "Time Stick did not return the read-only PTM capture within 300 ms. This capture is not used for USB MIDI clock synchronization."
            : operation == 1 ? "This firmware did not advertise I/O controls." : "I/O acknowledgment was not received. Do not resend uncertain TX bytes with a new sequence. Stop I/O. Its 15-second session timeout requires responsive firmware."
        throw NSError(domain:"TimeStickGNSS",code:408,userInfo:[NSLocalizedDescriptionKey:timeout])
    }
    func ramStatus() -> [String:Any] { lock.withLock { ramProgress } }
    func cancelRAMLoad() { lock.withLock { ramCancelled=true } }
    @MainActor func ramFirmwareInfo() async throws -> [String:Any] {
        let target: (UInt64,[UInt8]?) = try lock.withLock {
            guard source != 0,destination != 0,!commandBusy,!mayOwnActiveRun,!mayOwnGNSS else { throw error("Stop timing and GNSS before reading bootstrap capabilities.") }
            commandBusy=true;return (epoch,deviceMAC)
        }
        defer { lock.withLock { if epoch==target.0 { commandBusy=false } } }
        let reply=try await exchangeRAMAuthorization(TimeStickRAMAuthPacket(operation:1,request:1,owner:UUID(),body:[]),generation:target.0)
        let device=try TimeStickRAMAuthDevice(reply.body)
        guard target.1==nil || target.1==device.mac else { throw error("Bootstrap identity differs from the connected Time Stick.") }
        return device.dictionary
    }
    @MainActor func loadRAM(_ input: TimeStickRAMLoadInput, expected: TimeStickRAMExpectedDevice? = nil) async throws -> [String:Any] {
        if expected != nil,case .pinned=input {throw error("Selected-device signed loading requires a signed RAM package.")}
        let generation: UInt64 = try lock.withLock {
            guard source != 0, destination != 0, !commandBusy, !mayOwnActiveRun, !mayOwnGNSS else {
                throw error("Stop timing before loading firmware through the selected bootstrap.")
            }
            if let expected,let deviceMAC,deviceMAC != expected.mac {throw error("The connected Time Stick differs from the selected release target.")}
            commandBusy=true;ramCancelled=false;return epoch
        }
        defer { lock.withLock { if epoch==generation { commandBusy=false;ramPending=nil;ramReply=nil;ramAuthPending=nil;ramAuthReply=nil } } }
        let isCancelled: () -> Bool = { [weak self] in
            guard let self else { return true }
            return self.lock.withLock { self.ramCancelled || self.epoch != generation }
        }
        let update: (String,Int,Int) -> Void = { [weak self] phase,done,total in
            self?.lock.withLock { self?.ramProgress=["phase":phase,"completedBytes":done,"totalBytes":total] }
        }
        let image: TimeStickRAMImage, owner: UUID, sequence: UInt32, deadline: TimeInterval?
        switch input {
        case .pinned(let pinned): image=pinned;owner=UUID();sequence=0;deadline=nil
        case .signed(let package,let appVersion):
            let authorization = TimeStickRAMAuthorizationSession(exchange:{ [weak self] packet in
                guard let self else { throw TimeStickRAMAuthError("USB connection closed.") }
                return try await self.exchangeRAMAuthorization(packet,generation:generation)
            },cancelled:isCancelled,progress:update)
            let handoff = try await authorization.authorize(package,appVersion:appVersion,expectedMAC:expected?.mac ?? lock.withLock { deviceMAC },expectedSerial:expected?.serial)
            image=handoff.image;owner=handoff.owner;sequence=handoff.lastRequestID;deadline=handoff.deadline
        }
        let session=TimeStickRAMSession(owner:owner,initialSequence:sequence,deadline:deadline,exchange: { [weak self] packet in
            guard let self else { throw TimeStickRAMError("USB connection closed.") }
            return try await self.exchangeRAM(packet,generation:generation)
        },cancelled:isCancelled,progress: { [weak self] phase,done,total in
            self?.lock.withLock { self?.ramProgress=["phase":phase,"completedBytes":done,"totalBytes":total,"mac":image.mac,"version":image.version] }
        })
        return try await session.load(image)
    }
    @MainActor private func exchangeRAMAuthorization(_ packet: TimeStickRAMAuthPacket,generation: UInt64) async throws -> TimeStickRAMAuthPacket {
        let endpoint: MIDIEndpointRef = try lock.withLock {
            guard epoch==generation,source != 0,destination != 0 else { throw error("USB disconnected during RAM authorization.") }
            ramAuthPending=packet;ramAuthReply=nil;return destination
        }
        defer { lock.withLock { if epoch==generation { ramAuthPending=nil;ramAuthReply=nil } } }
        guard let bytes=packet.wire(),transmit(output,endpoint,bytes)==noErr else { throw error("The RAM authorization request could not be sent.") }
        // Signature verification can take longer than an ordinary USB request.
        // QUERY also allows a timing heartbeat to identify a running image.
        for _ in 0..<(packet.operation==0x12 ? 1000 : packet.operation==1 ? 400 : 100) {
            await withCheckedContinuation { continuation in DispatchQueue.global().asyncAfter(deadline:.now()+0.005) { continuation.resume() } }
            let reply: TimeStickRAMAuthPacket? = try lock.withLock {
                guard epoch==generation,source != 0 else { throw error("USB disconnected during RAM authorization.") }
                if packet.operation==1, ramAuthReply==nil, let arrival=lastArrival,
                   ProcessInfo.processInfo.systemUptime-arrival<2, deviceMAC != nil {
                    throw error("Timing firmware is already running on this Time Stick. Choose Connect to use it. To replace its temporary firmware, unplug it, choose Load timing firmware, then reconnect it while Time Card Studio stays open.")
                }
                return ramAuthReply
            }
            if let reply { return reply }
        }
        throw TimeStickRAMAuthTimeout()
    }
    @MainActor private func exchangeRAM(_ packet: TimeStickRAMPacket,generation: UInt64) async throws -> TimeStickRAMPacket {
        let endpoint: MIDIEndpointRef = try lock.withLock {
            guard epoch==generation, source != 0, destination != 0 else { throw error("USB disconnected during firmware loading.") }
            ramPending=packet;ramReply=nil;return destination
        }
        guard let bytes=packet.wire(), transmit(output,endpoint,bytes)==noErr else { throw error("The firmware request could not be sent.") }
        for _ in 0..<100 {
            // Bounded acknowledgment wait is preserved even if cancellation arrives after send.
            await withCheckedContinuation { continuation in DispatchQueue.global().asyncAfter(deadline:.now()+0.005) { continuation.resume() } }
            let reply: TimeStickRAMPacket? = try lock.withLock {
                guard epoch==generation,source != 0 else { throw error("USB disconnected during firmware loading.") }
                return ramReply
            }
            if let reply { return reply }
        }
        throw TimeStickRAMError(packet.operation==1 ? "Time Stick did not respond to the firmware loader. Reconnect it and try again. If this continues, its USB connection or bootstrap needs service." : "Firmware acknowledgment timed out.")
    }
    /// Read-only discovery. Mutating operations use the separately gated exchange below.
    @MainActor func firmwareInfo() async throws -> [String: Any] {
        guard closingTask == nil, !connecting else { throw error("Wait for the USB connection to finish.") }
        let transferID=UUID()
        let request: (UInt64,MIDIEndpointRef,[UInt8]?) = try lock.withLock {
            guard source != 0, destination != 0, !commandBusy, !mayOwnActiveRun, !mayOwnGNSS else {
                throw error("Connect Time Stick and stop PTP and GNSS receive before checking firmware updates.")
            }
            commandBusy=true;firmwareTransferID=transferID;firmwareReply=nil;firmwareDeviceInfo=nil;firmwareInfoArrival=nil
            return (epoch,destination,deviceMAC)
        }
        defer { lock.withLock { if epoch==request.0 { commandBusy=false;firmwareTransferID=nil;firmwareReply=nil } } }
        let bytes=TimeStickFirmwarePacket(operation:1,requestID:1,transferID:transferID,body:[]).requestBytes()!
        guard transmit(output,request.1,bytes)==noErr else { throw error("Could not send the firmware information request.") }
        // A resident's first QUERY verifies its journal, signed image and recovery
        // chain before replying. Allow one bounded five-second exchange, including
        // USB scheduling after reconfiguration. Never retransmit on timeout.
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds:50_000_000)
            let reply: TimeStickFirmwarePacket? = try lock.withLock {
                guard epoch==request.0,source != 0 else { throw error("USB disconnected while checking firmware support.") }
                return firmwareReply
            }
            if let reply {
                if let mac=reply.unavailableDeviceMAC ?? reply.busyDeviceMAC {
                    if let expected=request.2 {
                        guard mac == expected.map({ String(format:"%02x",$0) }).joined(separator:":") else {
                            throw error("Firmware information did not match the connected Time Stick.")
                        }
                    }
                    if reply.busyDeviceMAC != nil {
                        throw error("Time Stick has not confirmed that timing and USB cleanup are complete. Stop PTP and PPS/serial, then check firmware status again.")
                    }
                    return ["status":"unavailable","reason":"Persistent firmware updates are unavailable in this running image. Temporary timing firmware can still be used."]
                }
                guard var info=reply.deviceInfo(observedAtMilliseconds:(Date().timeIntervalSince1970*1000).rounded(.down)) else {
                    throw error("The device returned invalid firmware update information.")
                }
                if let mac=request.2 {
                    guard info["mac"] as? String == mac.map({ String(format:"%02x",$0) }).joined(separator:":") else {
                        throw error("Firmware information did not match the connected Time Stick.")
                    }
                }
                info["recoveryBootHold"] = TimeStickFirmwarePolicy.canHoldRecovery(info)
                lock.withLock { firmwareDeviceInfo=info;firmwareInfoArrival=ProcessInfo.processInfo.systemUptime }
                return ["status":"available","device":info]
            }
        }
        return ["status":"unavailable","reason":"Time Stick did not answer the firmware query. Check its USB connection. A missing reply does not establish whether recovery firmware is installed."]
    }
    @MainActor func firmwareExchange(operation: Int,requestID: Int,transfer: String,bodyBase64: String, includedPolicy: (([String: Any]?, UInt8, Data) -> Bool)? = nil) async throws -> String {
        guard let op=UInt8(exactly:operation), TimeStickFirmwarePacket.operations.contains(op),
              let request=UInt32(exactly:requestID),request>0,let uuid=UUID(uuidString:transfer),
              bodyBase64.utf8.count<=512,let data=Data(base64Encoded:bodyBase64),data.count<=384,
              data.base64EncodedString()==bodyBase64 else { throw error("Invalid firmware request.") }
        let frame=TimeStickFirmwarePacket(operation:op,requestID:request,transferID:uuid,body:Array(data))
        let target:(UInt64,MIDIEndpointRef)=try lock.withLock {
            guard source != 0,destination != 0,!commandBusy,!mayOwnActiveRun,!mayOwnGNSS,closingTask == nil else { throw error("Stop timing and wait for its cleanup before updating firmware.") }
            if op != 1 && op != 2 {
                let allowed: Bool
                if let includedPolicy {
                    allowed = includedPolicy(firmwareDeviceInfo, op, data)
                } else { allowed = TimeStickFirmwarePolicy.permits(firmwareDeviceInfo, operation: op) }
                guard allowed else { throw error("Persistent installation is unavailable until this recovery firmware is qualified.") }
                if [0x10,0x12,0x15,0x16,0x18,0x19,0x1a].contains(op) {
                    guard let arrival=firmwareInfoArrival, ProcessInfo.processInfo.systemUptime-arrival<2 else {
                        throw error("Check fresh firmware status before starting or activating an update.")
                    }
                }
            }
            commandBusy=true;firmwarePending=frame;firmwareReply=nil;return(epoch,destination)
        }
        defer { lock.withLock { if epoch==target.0 { commandBusy=false;firmwarePending=nil;firmwareReply=nil } } }
        guard let wire=frame.requestBytes(),transmit(output,target.1,wire)==noErr else { throw error("Firmware request could not be sent.") }
        // Erasing an inactive slot and checking its whole-image digest take longer
        // than timing commands. A timeout is still ambiguous and is never retried.
        let ticks = op == 0x12 ? 1200 : ([0x14,0x15,0x16,0x17,0x18,0x1a].contains(op) ? 600 : 60)
        for _ in 0..<ticks {
            await Self.acknowledgeTick()
            let response:TimeStickFirmwarePacket?=try lock.withLock {
                guard epoch==target.0,source != 0 else { throw error("Firmware connection changed. Reconnect and reconcile device status before another update command.") }
                return firmwareReply
            }
            if let response { return Data(response.body).base64EncodedString() }
        }
        throw error("Firmware acknowledgment was lost. Query its status before continuing; the operation was not retried.")
    }
    @MainActor func selectBootTiming(mac: [UInt8], serial: String) async throws {
        var entity: MIDIEntityRef = 0, device: MIDIDeviceRef = 0
        let physicalSource = lock.withLock { source }
        guard physicalSource != 0, MIDIEndpointGetEntity(physicalSource, &entity) == noErr,
              MIDIEntityGetDevice(entity, &device) == noErr,
              property(device, "SerialNumber" as CFString) == serial else {
            throw error("The USB MIDI device differs from the selected Ethernet Time Stick.")
        }
        let body = try await firmwareExchange(operation: 0x1b, requestID: 1, transfer: UUID().uuidString,
            bodyBase64: Data(mac).base64EncodedString(), includedPolicy: { _, op, _ in op == 0x1b })
        guard let reply = Data(base64Encoded: body), reply.count == 172,
              reply.prefix(2) == Data([0, 0]), Array(reply[20..<26]) == mac,
              String(decoding: reply[26..<58].prefix(while: { $0 != 0 }), as: UTF8.self) == serial else {
            throw error("Time Stick refused Timing mode or returned a different identity.")
        }
    }
    // Once submitted, cancellation waits for the bounded ACK window. Stop must not
    // race an already sent renewal or Start whose outcome is still unknown.
    private static func acknowledgeTick() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline:.now()+0.05) { continuation.resume() }
        }
    }
    @MainActor var clockOwnsHost: Bool { lock.withLock { clockPreviousProfile != nil } }
    @MainActor func clockUSBIdentity() throws -> (serial:String,mac:String) {
        try lock.withLock {
            var entity:MIDIEntityRef=0,device:MIDIDeviceRef=0
            guard source != 0, let mac=deviceMAC,
                  MIDIEndpointGetEntity(source,&entity)==noErr,
                  MIDIEntityGetDevice(entity,&device)==noErr else {
                throw error("Connect and identify the TimeStick before using host PTM.")
            }
            let serial=property(device,"SerialNumber" as CFString)
            guard !serial.isEmpty,serial.utf8.count<=31 else {throw error("The MIDI source has no physical USB serial number.")}
            return(serial,mac.map{String(format:"%02x",$0)}.joined(separator:":"))
        }
    }
    @MainActor func clockProbe() async throws {
        lock.withLock { clockPTMIdentifiedRun = nil }
        _ = try await clockPacket()
    }
    @MainActor func clockStartHost() async throws {
        try await clockProbe()
        try lock.withLock {
            guard !mayOwnActiveRun, !mayOwnGNSS, control?.bytes[31] == 0, control?.bytes[30] == 1 else {
                throw error("Stop PTP and PPS/serial before selecting iPhone to Time Stick.")
            }
            clockPreviousProfile = selectedProfile ?? 1
            selectedProfile = 4
        }
        _ = try await command(operation: 2)
        // Clock adjustments themselves renew this mode. A separate keepalive must not
        // make an interrupted controller look alive or interleave snapshot/correction.
        await cancelRenewals()?.value
    }
    @MainActor func clockSample() async throws -> TimeStickClockObservation {
        let reply = try await clockPacket()
        let useMIDI = reply.timestamp >= reply.sent && reply.timestamp <= reply.callback
        return try TimeStickClockObservation.decode(reply.raw, sent: reply.sent,
            received: useMIDI ? reply.timestamp : reply.callback, callback: reply.callback, midiTimestampUsed: useMIDI)
    }
    /// The device USB counter is not an Apple host-clock timestamp. Keep this
    /// independent from clockSample and from the pulse scheduling fit.
    @MainActor func clockPTMSample() async throws -> TimeStickPTMCapture {
        try await waitForCommandLane()
        let context = try lock.withLock { () throws -> (UInt64, UInt32) in
            guard let control, source != 0 else { throw error("Identify the timing session before reading PTM.") }
            return (epoch, control.uint(16))
        }
        // Timing cleanup resets the firmware I/O owner without removing USB MIDI.
        // A cached I/O status is therefore insufficient after Stop/Start. Identify
        // once for each clock session/run before requesting a read-only capture.
        if lock.withLock({clockPTMIdentifiedRun != context.1 || gnssState.status == nil}) {
            lock.withLock {gnssProtocolVersion=6}
            _ = try await sendGNSS(operation:1)
            try lock.withLock {
                guard epoch == context.0, control?.uint(16) == context.1 else {
                    throw error("The timing session changed during PTM identification.")
                }
                clockPTMIdentifiedRun = context.1
            }
        }
        let reply = try await sendGNSS(operation:9)
        return try TimeStickPTMCapture(packet:reply,arrival:TimeStickHostClock.now())
    }
    @MainActor func clockAdjust(ppb: Int32, generation: UInt32) async throws {
        _ = try await sendCommand(operation: 9, correction: ppb, sampleToken: generation)
    }
    @MainActor func clockStopHost() async throws {
        defer { lock.withLock { selectedProfile = clockPreviousProfile ?? 1; clockPreviousProfile = nil } }
        _ = try await command(operation: 3)
    }
    @MainActor func clockStep(from: TimeStickInstant, to: TimeStickInstant, generation: UInt32) async throws {
        let seconds = to.seconds - from.seconds, nanos = to.nanoseconds - from.nanoseconds
        guard let sec = Int32(exactly: seconds), let ns = Int32(exactly: nanos) else { throw error("Initial clock epoch difference is too large.") }
        _ = try await sendCommand(operation: 10, generation: UInt32(bitPattern: sec), correction: ns, sampleToken: generation)
    }
    @MainActor private func clockPacket() async throws -> (raw: [UInt8], sent: UInt64, timestamp: UInt64, callback: UInt64) {
        try await waitForCommandLane()
        let request: ([UInt8], UInt64, MIDIEndpointRef) = try lock.withLock {
            guard closingTask == nil, source != 0, destination != 0, let mac=deviceMAC, !commandBusy,
                  commandSequence < UInt32.max else { throw error("Connect and identify Time Stick before synchronizing clocks.") }
            commandSequence += 1;commandOperation = 8;clockReply = nil;commandBusy = true
            guard let bytes=TimeStickMIDIControl.command(nonce:commandNonce,sequence:commandSequence,operation:8,
                duration:0,mac:mac,profile:deviceProfile ?? 1) else { commandBusy=false;throw error("Invalid clock query.") }
            return (bytes,epoch,destination)
        }
        defer { lock.withLock { if epoch==request.1 {commandBusy=false;clockReply=nil} } }
        let sent = TimeStickHostClock.now()
        guard transmit(output,request.2,request.0)==noErr else { throw error("Clock query could not be sent.") }
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds:5_000_000)
            let reply = try lock.withLock { () throws -> (raw:[UInt8],timestamp:UInt64,callback:UInt64)? in
                guard epoch==request.1,source != 0 else { throw error("Time Stick disconnected during clock synchronization.") }
                return clockReply
            }
            if let reply { lock.withLock {clockSupported=true};return(reply.raw,sent,reply.timestamp,reply.callback) }
        }
        throw error("This Time Stick did not answer the clock-bridge query. Install clock-bridge firmware to use precision pulses.")
    }

    @MainActor private func sendCommand(operation: Int, extended: Bool = false, generation: UInt32 = 0, rate: UInt16 = 0, waitTicks: Int = 60, correction: Int32 = 0, sampleToken: UInt32 = 0) async throws -> [String: Any] {
        guard (1...11).contains(operation) else { throw error("Unsupported USB timing command.") }
        let request: ([UInt8], UInt64, UInt32, MIDIEndpointRef) = try lock.withLock {
            guard source != 0, destination != 0, let mac=deviceMAC,
                  let arrival=lastArrival, ProcessInfo.processInfo.systemUptime-arrival<2 else {
                throw error("Connect to Time Stick and wait for fresh USB telemetry first.")
            }
            guard !commandBusy else { throw error("Wait for the current command acknowledgment.") }
            guard operation==1 || control != nil || (operation==3 && mayOwnActiveRun) else { throw error("Connect and identify the Time Stick controls first.") }
            if operation==2 {
                guard !domainUnconfirmed else {throw error("Check the PTP domain before starting. The previous change was not confirmed.")}
                guard let control, control.result==0, control.bytes[31]==0, control.bytes[30]==1,
                      control.uint(12)==0, let arrival=controlArrival,
                      ProcessInfo.processInfo.systemUptime-arrival<2, !mayOwnActiveRun,
                      (exchangeRateSupported != true || exchangeRateHz != nil),
                      !extended || (continuousNegotiated && control.continuousSupported) else {
                    throw error("Wait for a fresh, idle device status before starting PTP.")
                }
            }
            if operation==6 {guard !mayOwnActiveRun,!mayOwnGNSS,control?.bytes[31]==0,control?.bytes[30]==1 else {throw error("Stop timing before checking app servo support.")}}
            if operation==9 || operation==10 {guard clockSupported,deviceProfile==4,mayOwnActiveRun,control?.uint(16)==sampleToken else {throw error("The host clock session is no longer active.")}}
            if operation==7 {guard appServoSupported==true,deviceProfile==3,mayOwnActiveRun,control?.uint(16)==generation else {throw error("The app servo generation is no longer active.")}}
            if operation==11 {
                guard let control,control.result==0,control.bytes[31]==0,control.bytes[30]==1,control.uint(12)==0,
                      let arrival=controlArrival,ProcessInfo.processInfo.systemUptime-arrival<2,!mayOwnActiveRun,!mayOwnGNSS,
                      rate==256 || domainSupported==true else {throw error("Configurable PTP domains require firmware 75 and an idle Time Stick.")}
                if rate != 256 {domainUnconfirmed=true}
            }
            if operation==5 {
                guard let control,control.result==0,control.bytes[31]==0,control.bytes[30]==1,control.uint(12)==0,
                      let arrival=controlArrival,ProcessInfo.processInfo.systemUptime-arrival<2,!mayOwnActiveRun,
                      rate==0 || exchangeRateSupported==true else {throw error("Identify a rate-capable, idle Time Stick before changing its PTP interval.")}
                if rate != 0 {exchangeRateHz=nil}
            }
            if operation==4 {
                guard extended, continuousNegotiated, continuousRun, mayOwnActiveRun,
                      generation != 0, generation==renewalGeneration else { throw error("The continuous PTP session is no longer active.") }
            }
            guard commandSequence<UInt32.max else { throw error("Reconnect to begin a new command session.") }
            commandSequence+=1; commandOperation=UInt8(operation)
            var profile:UInt8 = operation==1 ? 1 : operation==2 && dualRoleNegotiated ? (selectedProfile ?? deviceProfile ?? 1) : (deviceProfile ?? control?.profile ?? 1)
            if operation==2 && profile == 1 && appServoSupported==true {profile=3}
            commandProfile=profile
            guard let bytes=TimeStickMIDIControl.command(nonce:commandNonce,sequence:commandSequence,
                operation:UInt8(operation),duration:operation==2 ? (extended ? 15 : 60) : rate,mac:mac,
                extended:extended,generation:generation,profile:profile,correction:correction,sampleToken:sampleToken) else { throw error("Invalid USB timing command.") }
            commandBusy=true
            if operation==2 { mayOwnActiveRun=true;continuousRun=extended;renewalError=nil;interruptionReason=nil }
            return (bytes,epoch,commandSequence,destination)
        }
        refreshRunActivity()
        defer {
            lock.withLock { if epoch==request.1 { commandBusy=false } }
            refreshRunActivity()
        }
        let sent=transmit(output,request.3,request.0)
        guard sent==noErr else { throw error("USB command submission failed: \(sent)") }
        for tick in 0..<waitTicks {
            await Self.acknowledgeTick()
            let reply: TimeStickMIDIControl? = try lock.withLock {
                guard epoch==request.1,source != 0 else { throw error("USB monitoring disconnected; command state is unknown.") }
                guard let control,control.sequence==request.2,control.operation==operation else { return nil }
                return control
            }
            if let reply {
                if operation==7,reply.result==4 {throw NSError(domain:"TimeStickServoStale",code:4,userInfo:[NSLocalizedDescriptionKey:"A newer measurement arrived before the correction."])}
                guard reply.result==0 else { throw error("Device rejected command (status \(reply.result), firmware error \(reply.uint(12))).") }
                if operation==7 {
                    guard reply.profile==3,reply.uint(16)==generation,reply.bytes[31]==1,reply.uint(12)==0,
                          Int32(bitPattern:reply.uint(32))==correction,reply.uint(36)==TimeStickAppServo.addend(correction),reply.uint(40)<=2_000_000_000 else {
                        throw error("App servo correction readback did not match the active request.")
                    }
                }
                if operation==4 {
                    guard reply.continuousSupported, reply.uint(16)==generation, reply.bytes[31]==1 else {
                        throw error("The keep-alive did not confirm the active PTP generation.")
                    }
                }
                return reply.dictionary
            }
            if operation==4 && tick==29 || operation==7 && tick==5 {
                // Retry the exact same nonce/sequence/generation. The device caches
                // that result and does not extend the watchdog a second time.
                guard transmit(output,request.3,request.0)==noErr else { throw error("USB keep-alive retry failed.") }
            }
        }
        if operation==11 {throw NSError(domain:"TimeStickMIDI",code:11,userInfo:[NSLocalizedDescriptionKey:"No PTP domain acknowledgment. Check device controls before starting."])}
        if operation==6 {throw NSError(domain:"TimeStickMIDI",code:6,userInfo:[NSLocalizedDescriptionKey:"This firmware did not advertise app servo support."])}
        if operation==5 {throw NSError(domain:"TimeStickMIDI",code:5,userInfo:[NSLocalizedDescriptionKey:"No PTP rate acknowledgment. Refresh device controls before starting."])}
        let limit=lock.withLock { continuousRun ? "15-second session timeout" : "60-second run limit" }
        throw error("No device acknowledgment. Command state is unknown. If firmware remains responsive, its \(limit) requests Stop when it expires. Hardware cleanup is not confirmed.")
    }
    private func error(_ message: String) -> NSError { NSError(domain:"TimeStickMIDI",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
