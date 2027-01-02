import Darwin
import Foundation
import Network

#if os(macOS)
import SystemConfiguration
#endif

/// Classify the exact local link, not the system's default internet route.
/// The iOS/Catalyst probe never sends a datagram and is pinned to the selected
/// source IPv4 plus wired interface type. The real socket also uses IP_BOUND_IF.
private final class TimeStickNCMWiredProof: @unchecked Sendable {
    private let lock = NSLock()
    private let name: String, index: UInt32
    private var observed = false, valid = false, closed = false
    private var connection: NWConnection?
    init(name: String, index: UInt32, localIPv4: String) {
        self.name = name; self.index = index
        #if os(macOS)
        observed = true
        #else
        let parameters = NWParameters.udp
        parameters.requiredInterfaceType = .wiredEthernet
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(localIPv4), port: .any)
        let probe = NWConnection(host: NWEndpoint.Host(TimeStickNCMEnvelope.serviceIPv4),
            port: NWEndpoint.Port(rawValue: TimeStickNCMEnvelope.servicePort)!, using: parameters)
        connection = probe
        probe.pathUpdateHandler = { [weak self] path in self?.observe(path) }
        probe.stateUpdateHandler = { [weak self, weak probe] state in
            if let path = probe?.currentPath { self?.observe(path) }
            if case .failed = state { self?.invalidate() }
            if case .cancelled = state { self?.invalidate() }
        }
        probe.start(queue: DispatchQueue(label: "app.ispcs.timestick.ncm.wired"))
        #endif
    }
    private func observe(_ path: NWPath) {
        lock.lock(); defer { lock.unlock() }
        observed = true
        valid = !closed && path.status == .satisfied && path.usesInterfaceType(.wiredEthernet) &&
            path.availableInterfaces.contains { $0.type == .wiredEthernet && $0.name == name && $0.index == Int(index) }
    }
    private func invalidate() { lock.lock(); observed = true; valid = false; lock.unlock() }
    var state: (observed: Bool, valid: Bool) {
        lock.lock(); defer { lock.unlock() }
        #if os(macOS)
        // Includes local-only Ethernet adapters with no default gateway or internet service.
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let ethernet = interfaces.contains { (SCNetworkInterfaceGetBSDName($0) as String?) == name &&
            (SCNetworkInterfaceGetInterfaceType($0) as String?) == (kSCNetworkInterfaceTypeEthernet as String) }
        return (true, !closed && ethernet && if_nametoindex(name) == index)
        #else
        return (observed, valid && !closed)
        #endif
    }
    func close() {
        lock.lock(); closed = true; valid = false; lock.unlock()
        connection?.cancel()
    }
    deinit { close() }
}

/// Exact source IPv4 + IP_BOUND_IF + connected UDP peer. There is no Wi-Fi or route fallback.
@MainActor final class TimeStickNCMUDP: TimeStickNCMDatagram {
    private var descriptor: Int32 = -1
    private let name: String, index: UInt32, local: in_addr, remote: in_addr
    private let localMAC: [UInt8]
    var expectedDeviceMAC: [UInt8]? {
        // iOS can substitute its privacy placeholder for a hardware MAC.
        // An exposed USB MAC must agree with discovery before device selection.
        localMAC == [2,0,0,0,0,0] ? nil : localMAC
    }
    private var sourcePort: in_port_t = 0
    private let proof: TimeStickNCMWiredProof

    static func open(interface: String, localIPv4: String) async throws -> TimeStickNCMUDP {
        var sourceAddress = in_addr()
        guard inet_pton(AF_INET, localIPv4, &sourceAddress) == 1,
              localIPv4.hasPrefix("169.254."), localIPv4 != TimeStickNCMEnvelope.serviceIPv4 else {
            throw TimeStickNCMError("Select the live link-local IPv4 address assigned to the Time Stick interface.")
        }
        let index = if_nametoindex(interface)
        guard !interface.isEmpty, index != 0 else { throw TimeStickNCMError("Select the Time Stick wired interface.") }
        let proof = TimeStickNCMWiredProof(name: interface, index: index, localIPv4: localIPv4)
        do {
            for _ in 0..<20 {
                try Task.checkCancellation()
                if proof.state.valid { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard proof.state.valid else { throw TimeStickNCMError("The selected interface is not currently classified as wired Ethernet.") }
            return try TimeStickNCMUDP(interface: interface, index: index, localIPv4: localIPv4, proof: proof)
        } catch { proof.close(); throw error }
    }
    private init(interface: String, index: UInt32, localIPv4: String, proof: TimeStickNCMWiredProof) throws {
        var local = in_addr(), remote = in_addr()
        guard inet_pton(AF_INET, localIPv4, &local) == 1,
              inet_pton(AF_INET, TimeStickNCMEnvelope.serviceIPv4, &remote) == 1,
              localIPv4.hasPrefix("169.254."), local.s_addr != remote.s_addr else {
            throw TimeStickNCMError("Select the live link-local IPv4 address assigned to the Time Stick interface.")
        }
        name = interface; self.index = index; self.local = local; self.remote = remote; self.proof = proof
        localMAC = try Self.interfaceMAC(name: interface, index: index, local: local)
        descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { throw Self.failure("Create timing socket") }
        do {
            var bound = index
            guard setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &bound, socklen_t(MemoryLayout<UInt32>.size)) == 0 else {
                throw Self.failure("Bind timing interface")
            }
            var address = Self.address(local, port: 0)
            let boundAddress = withUnsafePointer(to: &address) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }}
            guard boundAddress == 0 else { throw Self.failure("Bind timing source IPv4") }
            address = Self.address(remote, port: TimeStickNCMEnvelope.servicePort.bigEndian)
            let connected = withUnsafePointer(to: &address) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }}
            guard connected == 0 else { throw Self.failure("Connect timing service") }
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Self.failure("Configure timing socket") }
            sourcePort = try endpoint(peer: false).sin_port
            try validate()
        } catch { Darwin.close(descriptor); descriptor = -1; throw error }
    }
    deinit { if descriptor >= 0 { Darwin.close(descriptor) }; proof.close() }
    func close() {
        if descriptor >= 0 { Darwin.close(descriptor); descriptor = -1 }
        proof.close()
    }
    func validate() throws {
        guard descriptor >= 0, proof.state.valid,
              try Self.interfaceMAC(name: name, index: index, local: local) == localMAC else {
            throw TimeStickNCMError("The selected wired interface is no longer available. Reconnect explicitly.")
        }
        var bound: UInt32 = 0, size = socklen_t(MemoryLayout<UInt32>.size)
        guard getsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &bound, &size) == 0,
              size == MemoryLayout<UInt32>.size, bound == index else { throw TimeStickNCMError("The timing interface binding changed.") }
        let source = try endpoint(peer: false), peer = try endpoint(peer: true)
        guard sourcePort != 0, source.sin_addr.s_addr == local.s_addr, source.sin_port == sourcePort,
              peer.sin_addr.s_addr == remote.s_addr, peer.sin_port == TimeStickNCMEnvelope.servicePort.bigEndian else {
            throw TimeStickNCMError("The timing service endpoint changed.")
        }
    }
    func send(_ bytes: [UInt8]) throws {
        guard bytes.count <= TimeStickNCMEnvelope.maximumSize else { throw TimeStickNCMError("Timing datagram is too large.") }
        try validate()
        let count = bytes.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, $0.count, 0) }
        guard count == bytes.count else { throw Self.failure("Send timing request") }
    }
    func receive() throws -> [UInt8]? {
        try validate()
        // An extra byte detects every oversized datagram, including a truncated one.
        var bytes = [UInt8](repeating: 0, count: TimeStickNCMEnvelope.maximumSize+1)
        let count = bytes.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
        if count < 0 {
            if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return nil }
            throw Self.failure("Receive timing response")
        }
        guard count <= TimeStickNCMEnvelope.maximumSize else { return [] }
        return Array(bytes.prefix(count))
    }
    private func endpoint(peer: Bool) throws -> sockaddr_in {
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            peer ? getpeername(descriptor, $0, &size) : getsockname(descriptor, $0, &size)
        }}
        guard result == 0, size == MemoryLayout<sockaddr_in>.size, address.sin_family == UInt8(AF_INET) else { throw Self.failure("Verify timing endpoint") }
        return address
    }
    private static func interfaceMAC(name: String, index: UInt32, local: in_addr) throws -> [UInt8] {
        guard if_nametoindex(name) == index else { throw TimeStickNCMError("Timing interface identity changed.") }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { throw failure("Read timing interface") }
        defer { freeifaddrs(head) }
        var item = head, addressFound = false, mac: [UInt8]?
        while let p = item {
            let v = p.pointee; item = v.ifa_next
            guard String(cString: v.ifa_name) == name, let address = v.ifa_addr,
                  v.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  v.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            if address.pointee.sa_family == UInt8(AF_INET) {
                addressFound = addressFound || UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr == local.s_addr
            } else if address.pointee.sa_family == UInt8(AF_LINK) {
                let link = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_dl.self).pointee
                let offset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int(link.sdl_nlen)
                if link.sdl_index == index, link.sdl_type == 6, link.sdl_alen == 6, offset+6 <= Int(link.sdl_len) {
                    mac = Array(UnsafeBufferPointer(start: UnsafeRawPointer(address).advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: 6))
                }
            }
        }
        guard addressFound, let mac, mac[0]&1 == 0, mac.contains(where: { $0 != 0 }) else {
            throw TimeStickNCMError("The selected wired IPv4 address or Ethernet identity is no longer present.")
        }
        return mac
    }
    private static func address(_ ip: in_addr, port: in_port_t) -> sockaddr_in {
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = UInt8(AF_INET); address.sin_addr = ip; address.sin_port = port; return address
    }
    private static func failure(_ operation: String) -> TimeStickNCMError {
        TimeStickNCMError("\(operation): \(String(cString: strerror(errno)))")
    }
}
