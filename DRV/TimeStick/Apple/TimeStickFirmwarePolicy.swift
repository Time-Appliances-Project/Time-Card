import Foundation

/// Populate only after physical interruption/rollback tests of the exact recovery image.
struct TimeStickFirmwarePolicy {
    static let qualifiedRecoveryImages: Set<String> = []
    // Read-only hold admission is separate from physical flash qualification.
    static let recoveryHoldImages: Set<String> = [
        // Ethernet selector for 80.4. HOLD only, pending physical qualification.
        "7890ea8c56e0d8aa859edae74699490a89e3434646f72a87028fa8c5ec024fff",
        // Resident 71. Physical HOLD/RESUME and code identity verified on both V3 boards.
        "11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7",
        "f8c6320fcafc873ddffd9b3d1d38fd2004340da26592a1ca978ac8deac8323cd",
        "d0d6471bcfb0270a764021c9cdbedebc7d02afe5e9e5533e5de2b88b39e00c11",
        "fac5b4f2df5e6eb868d919d9de1a0d9b23ee0071432ff301284f6ced93259b79",
    ]
    static func canHoldRecovery(_ info: [String:Any]?) -> Bool {
        guard let info, let hash=info["recoveryImageSHA256"] as? String else { return false }
        return recoveryHoldImages.contains(hash) &&
            info["recoveryIdentityScope"] as? String == "resident-chain-v1" &&
            info["recoveryProtocol"] as? String == "tstk-ab-v1" &&
            info["bootState"] as? String == "rescue" &&
            info["timingIdle"] as? Bool == true && info["cleanupConfirmed"] as? Bool == true
    }
    static func permits(_ info: [String:Any]?, operation: UInt8) -> Bool {
        if operation == 0x19 { return canHoldRecovery(info) }
        guard let info, let hash=info["recoveryImageSHA256"] as? String,
              qualifiedRecoveryImages.contains(hash) else { return false }
        return capabilitiesPermit(info, operation: operation)
    }
    /// A trial application's confirmation bridge cannot authorize slot writes.
    static func capabilitiesPermit(_ info: [String:Any], operation: UInt8) -> Bool {
        guard info["recoveryIdentityScope"] as? String == "resident-chain-v1",
              info["recoveryProtocol"] as? String == "tstk-ab-v1",
              info["timingIdle"] as? Bool == true, info["cleanupConfirmed"] as? Bool == true else { return false }
        if operation == 0x1a {
            return info["protectedRecovery"] as? Bool == true &&
                info["bootState"] as? String == "rescue"
        }
        if operation == 0x16 {
            return info["trialConfirmation"] as? Bool == true && info["bootState"] as? String == "trial"
        }
        if operation == 0x18 {
            return info["recoveryEntry"] as? Bool == true && info["bootState"] as? String == "confirmed"
        }
        guard [0x10,0x11,0x12,0x13,0x14,0x15,0x17].contains(operation),
              info["inactiveSlotStaging"] as? Bool == true, info["atomicActivation"] as? Bool == true,
              info["protectedRecovery"] as? Bool == true, info["trialBootRollback"] as? Bool == true,
              ["confirmed","rescue"].contains(info["bootState"] as? String ?? "") else { return false }
        return true
    }
}
