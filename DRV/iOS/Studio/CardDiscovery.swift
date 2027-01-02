// SPDX-License-Identifier: BSD-3-Clause
import Foundation
import Network
import Observation

// A router can rewrite the UDP source. Accept a private host hint only from
// a private sender. Neither address is ever used to construct a request.
struct CardHints {
    private var seen: [String: ContinuousClock.Instant] = [:]
    var hosts: [String] { seen.keys.sorted() }

    private static func isPrivate(_ ip: IPv4Address) -> Bool {
        let bytes = ip.rawValue
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
               (bytes[0] == 192 && bytes[1] == 168)
    }

    static func isPrivateHost(_ host: String) -> Bool {
        guard let candidate = IPv4Address(host), isPrivate(candidate) else { return false }
        return candidate.rawValue.map(String.init).joined(separator: ".") == host
    }

    mutating func receive(_ data: Data, from ip: IPv4Address, now: ContinuousClock.Instant) {
        let prefix = "TimeCardStudio/1 "
        guard Self.isPrivate(ip), data.count <= prefix.utf8.count + 15,
              let message = String(data: data, encoding: .ascii), message.hasPrefix(prefix) else { return }
        let host = String(message.dropFirst(prefix.count))
        guard Self.isPrivateHost(host) else { return }
        guard seen[host] != nil || seen.count < 8 else { return }
        seen[host] = now
    }

    mutating func expire(at now: ContinuousClock.Instant) {
        seen = seen.filter { $0.value.duration(to: now) < .seconds(12) }
    }
}

@MainActor @Observable
final class CardDiscovery {
    private var listener: NWListener?
    private(set) var hints = CardHints()
    private(set) var unavailable = false

    func start() {
        stop()
        unavailable = false
        let parameters = NWParameters.udp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        #if !targetEnvironment(simulator)
        parameters.requiredInterfaceType = .wifi
        #endif
        do {
            let socket = try NWListener(using: parameters, on: 9463)
            listener = socket
            socket.stateUpdateHandler = { [weak self, weak socket] state in
                MainActor.assumeIsolated {
                    guard let self, let socket, self.listener === socket else { return }
                    switch state {
                    case .ready: self.unavailable = false
                    case .failed, .waiting: self.unavailable = true
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self, weak socket] connection in
                guard case let .hostPort(.ipv4(ip), _) = connection.endpoint else {
                    connection.cancel()
                    return
                }
                connection.start(queue: .main)
                connection.receiveMessage { [weak self, weak socket] data, _, _, error in
                    defer { connection.cancel() }
                    MainActor.assumeIsolated {
                        guard let self, let socket, self.listener === socket, let data, error == nil else { return }
                        self.hints.receive(data, from: ip, now: .now)
                    }
                }
            }
            socket.start(queue: .main)
        } catch {
            unavailable = true
        }
    }

    func tick() { hints.expire(at: .now) }

    func stop() {
        listener?.cancel()
        listener = nil
        hints = CardHints()
    }
}
