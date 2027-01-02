import Darwin
import Foundation

/// A bounded echo test over the selected cable. It never sends firmware commands.
@MainActor enum TimeStickEthernetProbe {
    static let port: UInt16 = 50803
    static func packet(nonce: [UInt8], sequence: UInt32, size: Int) -> [UInt8] {
        precondition(nonce.count == 16 && [64,512,1472].contains(size))
        var bytes = [UInt8](repeating:0,count:size)
        bytes.replaceSubrange(0..<4,with:Array("TSEP".utf8));bytes.replaceSubrange(4..<20,with:nonce)
        TimeStickNCMEnvelope.put(&bytes,20,sequence)
        for i in 24..<size { bytes[i] = UInt8(truncatingIfNeeded:i &* 17 &+ Int(sequence)) }
        return bytes
    }
    static func run(interface: String, localIPv4: String, peerIPv4: String, expectedMAC: String,
                    validate: @escaping @MainActor () throws -> Void) async throws -> [String:Any] {
        var peer=in_addr(), local=in_addr()
        guard inet_pton(AF_INET,peerIPv4,&peer)==1, inet_pton(AF_INET,localIPv4,&local)==1,
              peerIPv4.hasPrefix("169.254."),peerIPv4 != localIPv4,
              peerIPv4 != TimeStickNCMEnvelope.serviceIPv4, !peerIPv4.hasSuffix(".255"), !peerIPv4.hasSuffix(".0") else {
            throw TimeStickNCMError("Choose the echo peer's link-local IPv4 address on the Ethernet cable.")
        }
        let proof=try await TimeStickNCMUDP.open(interface:interface,localIPv4:localIPv4)
        defer { proof.close() }
        let initialStatus=try await TimeStickEthernetBootstrap.statusPayload(transport:proof,validate:validate)
        let mac=Array(initialStatus[22..<28])
        guard mac.map({String(format:"%02x",$0)}).joined(separator:":")==expectedMAC else {
            throw TimeStickNCMError("The selected Ethernet stick changed before testing.")
        }
        let fd=socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP)
        guard fd >= 0 else {throw failure("Open echo socket")};defer { Darwin.close(fd) }
        var index=if_nametoindex(interface), one:Int32=1
        guard setsockopt(fd,IPPROTO_IP,IP_BOUND_IF,&index,socklen_t(MemoryLayout<UInt32>.size))==0,
              setsockopt(fd,IPPROTO_IP,IP_DONTFRAG,&one,socklen_t(MemoryLayout<Int32>.size))==0 else { throw failure("Pin cable test") }
        func address(_ ip:in_addr,_ port:UInt16)->sockaddr_in {
            var a=sockaddr_in();a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);a.sin_family=UInt8(AF_INET);a.sin_addr=ip;a.sin_port=port.bigEndian;return a
        }
        var a=address(local,0)
        let bound=withUnsafePointer(to:&a){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        guard bound==0 else {throw failure("Bind cable source")}
        a=address(peer,port)
        let connected=withUnsafePointer(to:&a){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        guard connected==0,fcntl(fd,F_SETFL,O_NONBLOCK)==0 else {throw failure("Connect echo peer")}
        let nonce=(0..<16).map{_ in UInt8.random(in:0...255)}, started=ProcessInfo.processInfo.systemUptime
        let id=UUID().uuidString.lowercased()
        var report:[String:Any] = ["schemaVersion":1,"kind":"wired-ethernet-echo","id":id,
            "interface":interface,"interfaceIndex":index,"localIPv4":localIPv4,"peerIPv4":peerIPv4,"peerPort":Int(port),
            "deviceMAC":expectedMAC,"nonce":Data(nonce).base64EncodedString(),"startedAt":ISO8601DateFormatter().string(from:Date()),
            "firmwareWrites":0,"clockCommands":0,"resetCommands":0,"sent":0,"received":0,"rejected":0,"sizes":[64,512,1472],"plannedPackets":120,"state":"running",
            "firmwareStatusBefore":Data(initialStatus).base64EncodedString()]
        let directory=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("TimeStick")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        func save() throws {try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("ethernet-probe-last.json"),options:.atomic)}
        try save()
        var latencies=[Double](), sizes=[String:Int](), sent=0, rejected=0
        do {
            for sequence in 1...120 {
                try validate();try Task.checkCancellation();try proof.validate()
                guard ProcessInfo.processInfo.systemUptime-started < 45 else {throw TimeStickNCMError("Cable test reached its 45-second limit.")}
                let size=[64,512,1472][(sequence-1)%3], payload=packet(nonce:nonce,sequence:UInt32(sequence),size:size)
                let before=ProcessInfo.processInfo.systemUptime
                let count=payload.withUnsafeBytes{Darwin.send(fd,$0.baseAddress,$0.count,0)}
                guard count==payload.count else {throw failure("Send cable packet")};sent += 1
                var accepted=false
                while ProcessInfo.processInfo.systemUptime-before < 0.25 {
                    try validate();try Task.checkCancellation();try proof.validate()
                    var reply=[UInt8](repeating:0,count:1473)
                    let n=reply.withUnsafeMutableBytes{Darwin.recv(fd,$0.baseAddress,$0.count,0)}
                    if n >= 0 {
                        if n==payload.count && Array(reply.prefix(n))==payload {
                            latencies.append((ProcessInfo.processInfo.systemUptime-before)*1000);sizes[String(size),default:0] += 1;accepted=true;break
                        }
                        rejected += 1
                    } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {throw failure("Receive cable echo")}
                    try await Task.sleep(nanoseconds:2_000_000)
                }
                report["sent"]=sent;report["received"]=latencies.count;report["rejected"]=rejected;report["receivedBySize"]=sizes
                report["lastSequence"]=sequence;report["lastPacketAcknowledged"]=accepted
                if sequence%10==0 {try save()}
                try await Task.sleep(nanoseconds:40_000_000)
            }
            report["state"] = latencies.count==120 ? "passed" : "packet-loss"
        } catch {report["state"]="stopped";report["error"]=error.localizedDescription}
        do {
            let finalStatus=try await TimeStickEthernetBootstrap.statusPayload(transport:proof,validate:validate)
            guard Array(finalStatus[22..<28])==mac else {throw TimeStickNCMError("The firmware identity changed during the cable test.")}
            report["firmwareStatusAfter"]=Data(finalStatus).base64EncodedString()
        } catch {report["firmwareStatusError"]=error.localizedDescription}
        report["endedAt"]=ISO8601DateFormatter().string(from:Date());report["elapsedSeconds"]=ProcessInfo.processInfo.systemUptime-started
        report["rttMilliseconds"]=latencies
        if !latencies.isEmpty {let sorted=latencies.sorted();report["medianRTTMilliseconds"]=sorted[sorted.count/2];report["maximumRTTMilliseconds"]=sorted.last!}
        try save();return report
    }
    private static func failure(_ operation:String)->TimeStickNCMError {TimeStickNCMError("\(operation): \(String(cString:strerror(errno)))")}
}
