import Foundation

/// Admission and receipt checks for capturing resident 71 after an external reset.
/// This state machine permits one HOLD only. It has no reset or flash operation.
struct TimeStickRecoveryCapture {
    static let resident71 = "11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7"
    enum Action { case awaitRestart, hold }
    enum Failure: Error { case identity, unsupported, unsafeState, alreadyRequested, badReceipt, confirmationChanged }
    enum Phase { case armed, requested, acknowledged, verified }
    let serial: String
    let mac: String
    private(set) var phase: Phase = .armed
    private var confirmedCounter: UInt32?
    private var confirmedHash: String?

    private func identity(_ info: [String:Any]) throws {
        guard info["serial"] as? String == serial, info["mac"] as? String == mac else { throw Failure.identity }
        guard info["recoveryImageSHA256"] as? String == Self.resident71,
              info["recoveryIdentityScope"] as? String == "resident-chain-v1",
              info["recoveryProtocol"] as? String == "tstk-ab-v1" else { throw Failure.unsupported }
    }
    mutating func begin(_ info: [String:Any]) throws -> Action {
        guard phase == .armed else { throw Failure.alreadyRequested }
        try identity(info)
        guard let boot = info["bootState"] as? String else { throw Failure.unsafeState }
        if boot == "confirmed" || boot == "trial" { return .awaitRestart }
        guard TimeStickFirmwarePolicy.canHoldRecovery(info),
              let counter = info["confirmedReleaseCounter"] as? UInt32,
              let hash = info["confirmedImageSHA256"] as? String,
              hash.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Failure.unsafeState }
        confirmedCounter = counter; confirmedHash = hash; phase = .requested
        return .hold
    }
    mutating func acknowledge(_ bytes: [UInt8]) throws {
        guard phase == .requested, bytes.count == 172, bytes[0] == 0, bytes[1] == 0, bytes[2] <= 6, bytes[3] == 0 else { throw Failure.badReceipt }
        let receiptMAC = bytes[20..<26].map { String(format:"%02x",$0) }.joined(separator:":")
        let name = Array(serial.utf8)
        guard !name.isEmpty, name.count <= 32, receiptMAC == mac,
              Array(bytes[26..<58]) == name + Array(repeating:0,count:32-name.count) else { throw Failure.identity }
        let counter = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[16+$1]) << (8*$1) }
        let hash = bytes[90..<122].map { String(format:"%02x",$0) }.joined()
        guard counter == confirmedCounter, hash == confirmedHash else { throw Failure.confirmationChanged }
        phase = .acknowledged
    }
    /// Call only after the resident's ten-second automatic boot window has elapsed.
    mutating func verifyStillHeld(_ info: [String:Any]) throws {
        guard phase == .acknowledged else { throw Failure.badReceipt }
        try identity(info)
        guard TimeStickFirmwarePolicy.canHoldRecovery(info) else { throw Failure.unsafeState }
        guard info["confirmedReleaseCounter"] as? UInt32 == confirmedCounter,
              info["confirmedImageSHA256"] as? String == confirmedHash else { throw Failure.confirmationChanged }
        phase = .verified
    }
}
