import Foundation

struct TimeStickNCMError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// TSN1 carries raw public timing payloads over UDP. CRC detects corruption; it is not authentication.
struct TimeStickNCMEnvelope {
    static let serviceIPv4 = "169.254.100.1"
    static let servicePort: UInt16 = 50802
    static let maximumSize = 150
    enum Operation: UInt8 { case control = 1, status = 2, bootIdentity = 3 }
    let operation: Operation
    let response: Bool
    let nonce: UInt32
    let requestID: UInt32
    let payload: [UInt8]

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }
    static func uint(_ bytes: [UInt8], _ offset: Int, _ count: Int = 4) -> UInt32 {
        (0..<count).reduce(0) { $0 | UInt32(bytes[offset+$1]) << (8*$1) }
    }
    static func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32, _ count: Int = 4) {
        for i in 0..<count { bytes[offset+i] = UInt8(truncatingIfNeeded: value >> (8*i)) }
    }
    private static func validLength(_ operation: Operation, _ response: Bool) -> Int {
        switch operation {
        case .control: return response ? 32 : 22
        case .status: return response ? 126 : 0
        case .bootIdentity: return response ? 40 : 0
        }
    }
    func encoded() -> [UInt8]? {
        guard nonce != 0, requestID != 0, payload.count == Self.validLength(operation, response) else { return nil }
        if operation == .control && !response {
            guard Self.uint(payload, 0) == nonce, Self.uint(payload, 4) == requestID else { return nil }
        }
        var bytes: [UInt8] = [0x54,0x53,0x4e,0x31,1,operation.rawValue,response ? 1 : 0,0] + [UInt8](repeating: 0, count: 12)
        Self.put(&bytes, 8, nonce); Self.put(&bytes, 12, requestID); Self.put(&bytes, 16, UInt32(payload.count), 2)
        bytes += payload
        let crc = Self.crc32(bytes)
        bytes += (0..<4).map { UInt8(truncatingIfNeeded: crc >> (8*$0)) }
        return bytes
    }
    static func decode(_ bytes: [UInt8]) -> TimeStickNCMEnvelope? {
        guard (24...maximumSize).contains(bytes.count), Array(bytes.prefix(5)) == [0x54,0x53,0x4e,0x31,1],
              let operation = Operation(rawValue: bytes[5]), bytes[6] <= 1,
              bytes[7] == 0, bytes[18] == 0, bytes[19] == 0 else { return nil }
        let response = bytes[6] == 1, length = Int(uint(bytes, 16, 2))
        guard length == validLength(operation, response), bytes.count == 24+length,
              uint(bytes, 8) != 0, uint(bytes, 12) != 0,
              crc32(Array(bytes.prefix(bytes.count-4))) == uint(bytes, bytes.count-4) else { return nil }
        let payload = Array(bytes[20..<(20+length)])
        if operation == .control && !response {
            guard uint(payload, 0) == uint(bytes, 8), uint(payload, 4) == uint(bytes, 12) else { return nil }
        }
        return TimeStickNCMEnvelope(operation: operation, response: response, nonce: uint(bytes, 8), requestID: uint(bytes, 12), payload: payload)
    }
    var control: TimeStickMIDIControl? {
        guard response, let control=TimeStickMIDIControl.decodeRaw(Array(payload.prefix(32))), control.profile==1,!control.dualRoleSupported else { return nil }
        // TSN1 currently carries follower telemetry only. GM snapshots use USB MIDI.
        return control
    }
    var telemetry: TimeStickMIDITelemetry? {
        guard response, operation == .status, payload.count == 126 else { return nil }
        return TimeStickMIDITelemetry.decodeRaw(Array(payload.dropFirst(32)))
    }
}

/// The controller owns one transport. Fakes implement this seam without opening a network connection.
@MainActor protocol TimeStickNCMDatagram: AnyObject {
    /// The direct USB adapter's board identity when the OS exposes its MAC.
    var expectedDeviceMAC: [UInt8]? { get }
    func validate() throws
    func send(_ bytes: [UInt8]) throws
    func receive() throws -> [UInt8]?
    func close()
}

extension TimeStickNCMDatagram {
    var expectedDeviceMAC: [UInt8]? { nil }
}
