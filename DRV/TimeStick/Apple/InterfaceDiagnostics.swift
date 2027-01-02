import Darwin
import Foundation
import Network

final class InterfaceDiagnostics {
    private let monitor = NWPathMonitor(requiredInterfaceType: .wiredEthernet)
    private let generalMonitor = NWPathMonitor()
    private var interfaceTypes: [String: String] = [:]
    private let queue = DispatchQueue(label: "org.ispcs.timestick.interfaces")
    private var pathStatus = "checking"
    private var pathReason: String?
    private var wiredNames: [String] = []

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            switch path.status {
            case .satisfied: self.pathStatus = "available"
            case .requiresConnection: self.pathStatus = "requires connection"
            case .unsatisfied: self.pathStatus = "unavailable"
            @unknown default: self.pathStatus = "unknown"
            }
            self.pathReason = nil
            if path.status == .unsatisfied {
                switch path.unsatisfiedReason {
                case .notAvailable: self.pathReason = "notAvailable"
                case .cellularDenied: self.pathReason = "cellularDenied"
                case .wifiDenied: self.pathReason = "wifiDenied"
                case .localNetworkDenied: self.pathReason = "localNetworkDenied"
                case .vpnInactive: self.pathReason = "vpnInactive"
                @unknown default: self.pathReason = "unknown"
                }
            }
            self.wiredNames = path.availableInterfaces.filter { $0.type == .wiredEthernet }.map(\.name).sorted()
            for name in self.wiredNames { self.interfaceTypes[name] = "wired" }
        }
        generalMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            for interface in path.availableInterfaces {
                switch interface.type {
                case .wiredEthernet: self.interfaceTypes[interface.name] = "wired"
                case .wifi: self.interfaceTypes[interface.name] = "wifi"
                case .cellular: self.interfaceTypes[interface.name] = "cellular"
                case .loopback: self.interfaceTypes[interface.name] = "loopback"
                case .other:
                    if self.interfaceTypes[interface.name] == nil { self.interfaceTypes[interface.name] = "unclassified" }
                @unknown default:
                    if self.interfaceTypes[interface.name] == nil { self.interfaceTypes[interface.name] = "unclassified" }
                }
            }
        }
        monitor.start(queue: queue)
        generalMonitor.start(queue: queue)
    }

    deinit { monitor.cancel(); generalMonitor.cancel() }

    static func classification(name: String, reported: String?) -> String {
        if name.hasPrefix("lo") { return "loopback" }
        if ["utun", "ipsec", "ppp"].contains(where: name.hasPrefix) { return "vpn" }
        if name.hasPrefix("pdp_ip") { return "cellular" }
        if ["awdl", "llw"].contains(where: name.hasPrefix) { return "wifi" }
        return reported ?? "unclassified"
    }

    static func usableIPv4(_ address: String) -> Bool {
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1, address != "169.254.254.1" else { return false }
        let first = UInt32(bigEndian: parsed.s_addr) >> 24
        return first > 0 && first != 127 && first < 224
    }

    func snapshot() throws -> [String: Any] {
        var names = Set<String>()
        guard let list = if_nameindex() else { throw POSIXError(.EIO) }
        defer { if_freenameindex(list) }
        var entry = list
        while entry.pointee.if_index != 0, let name = entry.pointee.if_name {
            names.insert(String(cString: name)); entry = entry.advanced(by: 1)
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { throw POSIXError(.EIO) }
        defer { if let head { freeifaddrs(head) } }
        var flags: [String: UInt32] = [:], addresses: [String: Set<String>] = [:]
        var cursor = head
        while let entry = cursor {
            let value = entry.pointee; cursor = value.ifa_next
            let name = String(cString: value.ifa_name)
            names.insert(name); flags[name] = value.ifa_flags
            guard let addr = value.ifa_addr, [UInt8(AF_INET), UInt8(AF_INET6)].contains(addr.pointee.sa_family) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses[name, default: []].insert(String(cString: host))
            }
        }
        let types = queue.sync { interfaceTypes }
        let interfaces: [[String: Any]] = names.sorted().map { name in
            let kind = Self.classification(name: name, reported: types[name])
            return ["name": name, "type": kind, "isUp": (flags[name, default: 0] & UInt32(IFF_UP)) != 0,
             "isRunning": (flags[name, default: 0] & UInt32(IFF_RUNNING)) != 0,
             "addresses": addresses[name, default: []].sorted()]
        }
        return queue.sync {
            var result: [String: Any] = ["capturedAt": ISO8601DateFormatter().string(from: Date()), "wiredPath": pathStatus,
             "wiredInterfaces": wiredNames, "interfaces": interfaces]
            result["ipv4CandidateInterfaces"] = interfaces.compactMap { item -> String? in
                guard item["isUp"] as? Bool == true, item["isRunning"] as? Bool == true,
                      !["wifi", "cellular", "loopback", "vpn"].contains(item["type"] as? String ?? "unclassified"),
                      let addresses = item["addresses"] as? [String], addresses.contains(where: Self.usableIPv4) else { return nil }
                return item["name"] as? String
            }
            result["wiredPathScope"] = "OS path classification; it does not determine explicit interface reachability"
            if let pathReason { result["wiredPathReason"] = pathReason }
            return result
        }
    }
}
