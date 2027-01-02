import Foundation

/// Version 43 is the firmware-managed Ethernet bootstrap service. It does not
/// advertise a PTP servo. Only the USB ingress can invoke its reset operation.
@MainActor final class TimeStickEthernetBootstrap {
    private let transport: TimeStickNCMDatagram
    private let mac: [UInt8]
    private let validate: @MainActor () throws -> Void
    private let nonce: UInt32
    private var sequence: UInt32 = 0
    private var identified = false
    init(transport: TimeStickNCMDatagram, mac: [UInt8], nonce: UInt32 = .random(in: 1...UInt32.max),
         validate: @escaping @MainActor () throws -> Void) throws {
        guard mac.count == 6, mac[0]&1 == 0, mac.contains(where: { $0 != 0 }), nonce != 0 else {
            throw TimeStickNCMError("The Ethernet device identity is invalid.")
        }
        self.transport = transport; self.mac = mac; self.nonce = nonce; self.validate = validate
    }
    /// Read-only discovery does not claim the device. The OS may mask interface
    /// MAC addresses, so board identity comes from the USB-local firmware service.
    static func deviceMAC(transport: TimeStickNCMDatagram,
                          validate: @escaping @MainActor () throws -> Void) async throws -> [UInt8] {
        let raw = try await statusPayload(transport: transport, validate: validate)
        return Array(raw[22..<28])
    }
    static func statusPayload(transport: TimeStickNCMDatagram,
                              validate: @escaping @MainActor () throws -> Void) async throws -> [UInt8] {
        try validate(); try transport.validate(); try Task.checkCancellation()
        let nonce = UInt32.random(in: 1...UInt32.max)
        let request = TimeStickNCMEnvelope(operation: .status, response: false, nonce: nonce, requestID: 1, payload: [])
        try transport.send(request.encoded()!)
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            try validate(); try Task.checkCancellation()
            if let bytes = try transport.receive(), let reply = TimeStickNCMEnvelope.decode(bytes),
               reply.response, reply.operation == .status, reply.nonce == nonce, reply.requestID == 1 {
                let raw = reply.payload, mac = Array(reply.payload[22..<28])
                guard raw[28] == 43, raw[29] == 0x80, raw[30] == 1, raw[31] == 0,
                      mac[0]&1 == 0, mac.contains(where: { $0 != 0 }), mac != [2,0,0,0,0,0],
                      Array(raw[36..<42]) == mac, raw[43] == 43 else {
                    throw TimeStickNCMError("This Ethernet device did not report a compatible, idle bootstrap service.")
                }
                if let expected = transport.expectedDeviceMAC, mac != expected {
                    throw TimeStickNCMError("The reply belongs to a different Time Stick than the selected USB Ethernet interface. Wait for the interface to reconnect before trying again.")
                }
                return raw
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw TimeStickNCMError("This Ethernet firmware does not expose the no-reconnect loading service.")
    }
    /// Opcode 3 is supported only by Ethernet firmware that returns to the
    /// Ethernet-first flash resident. Older loaders may return to mask ROM.
    static func bootIdentity(transport: TimeStickNCMDatagram,
                             validate: @escaping @MainActor () throws -> Void) async throws -> (mac: [UInt8], serial: String) {
        try validate(); try transport.validate(); try Task.checkCancellation()
        let nonce = UInt32.random(in: 1...UInt32.max)
        let request = TimeStickNCMEnvelope(operation: .bootIdentity, response: false, nonce: nonce, requestID: 1, payload: [])
        try transport.send(request.encoded()!)
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            try validate(); try Task.checkCancellation()
            if let bytes = try transport.receive(), let reply = TimeStickNCMEnvelope.decode(bytes),
               reply.response, reply.operation == .bootIdentity, reply.nonce == nonce, reply.requestID == 1 {
                let raw = reply.payload, mac = Array(raw[2..<8]), field = raw[8..<40]
                guard raw[0] == 1, raw[1] == 1, mac[0] & 1 == 0, mac.contains(where: { $0 != 0 }),
                      let end = field.firstIndex(of: 0), field[end...].allSatisfy({ $0 == 0 }),
                      let serial = String(bytes: field[..<end], encoding: .ascii),
                      serial.range(of: "^[A-Za-z0-9_.-]{1,31}$", options: .regularExpression) != nil,
                      transport.expectedDeviceMAC.map({ $0 == mac }) ?? true else {
                    throw TimeStickNCMError("Ethernet-first boot identity is invalid.")
                }
                return (mac, serial)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw TimeStickNCMError("This Ethernet firmware did not report Ethernet-first startup support.")
    }
    func identify() async throws { identified = false; try await command(1); identified = true }
    func enterBootstrap() async throws {
        guard identified else { throw TimeStickNCMError("Identify this Ethernet device before requesting bootstrap.") }
        identified = false
        try await command(5)
    }
    private func command(_ operation: UInt8) async throws {
        try validate(); try transport.validate(); sequence += 1
        var payload = [UInt8](repeating: 0, count: 22)
        TimeStickNCMEnvelope.put(&payload, 0, nonce); TimeStickNCMEnvelope.put(&payload, 4, sequence)
        payload[8] = operation; payload[9] = 1; payload[10] = 43
        payload.replaceSubrange(16..<22, with: mac)
        let request = TimeStickNCMEnvelope(operation: .control, response: false, nonce: nonce, requestID: sequence, payload: payload)
        guard let wire = request.encoded() else { throw TimeStickNCMError("Invalid Ethernet bootstrap request.") }
        // Exactly one submission, including reset. Never retry an uncertain reset.
        try transport.send(wire)
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            try validate(); try Task.checkCancellation()
            if let bytes = try transport.receive(), let reply = TimeStickNCMEnvelope.decode(bytes),
               reply.response, reply.operation == .control, reply.nonce == nonce, reply.requestID == sequence {
                let raw = reply.payload
                guard Array(raw[0..<9]) == Array(payload[0..<9]), Array(raw[22..<28]) == mac,
                      raw[28] == 43, raw[29] == 0x80, raw[30] == 1, raw[31] == 0 else {
                    throw TimeStickNCMError("The Ethernet service did not confirm a compatible, idle bootstrap interface.")
                }
                guard raw[9] == 0 else { throw TimeStickNCMError("Time Stick refused the bootstrap request (\(raw[9])).") }
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw TimeStickNCMError(operation == 5 ? "Bootstrap activation was not acknowledged. No reset retry was sent. Check the connected device before trying again." : "This Ethernet firmware did not identify the no-reconnect loading service. Stock firmware still requires a reconnect.")
    }
}
