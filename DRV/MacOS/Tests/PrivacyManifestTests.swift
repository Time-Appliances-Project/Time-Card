/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import CoreFoundation

// This validates the audited declaration, not the behavior of arbitrary future
// code. Re-audit call sites and data flows when adding APIs, SDKs or networking.
let expectedReasons: [String: Set<String>] = [
    "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
    "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
    "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1", "3B52.1"]
]

func validManifest(_ manifest: [String: Any]) -> Bool {
    guard Set(manifest.keys) == ["NSPrivacyTracking", "NSPrivacyTrackingDomains",
        "NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"],
        let tracking = manifest["NSPrivacyTracking"] as? NSNumber,
        CFGetTypeID(tracking) == CFBooleanGetTypeID(), !tracking.boolValue,
        let domains = manifest["NSPrivacyTrackingDomains"] as? [String], domains.isEmpty,
        let collected = manifest["NSPrivacyCollectedDataTypes"] as? [Any], collected.isEmpty,
        let APIs = manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]],
        APIs.count == expectedReasons.count else { return false }
    var seen = Set<String>()
    for API in APIs {
        guard Set(API.keys) == ["NSPrivacyAccessedAPIType", "NSPrivacyAccessedAPITypeReasons"],
            let category = API["NSPrivacyAccessedAPIType"] as? String,
            seen.insert(category).inserted,
            let reasons = API["NSPrivacyAccessedAPITypeReasons"] as? [String],
            Set(reasons).count == reasons.count,
            expectedReasons[category] == Set(reasons) else { return false }
    }
    return seen == Set(expectedReasons.keys)
}

let manifestPath = CommandLine.arguments.dropFirst().first ?? "App/PrivacyInfo.xcprivacy"
let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
let manifest = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
precondition(validManifest(manifest), "Privacy manifest differs from the audited declaration: \(manifestPath)")

// Mutation cases prove that the checker rejects malformed or broadened claims.
var changed = manifest
changed["NSPrivacyTracking"] = true
precondition(!validManifest(changed))
changed = manifest; changed["NSPrivacyTracking"] = 0
precondition(!validManifest(changed))
changed = manifest; changed.removeValue(forKey: "NSPrivacyCollectedDataTypes")
precondition(!validManifest(changed))
changed = manifest; changed["NSPrivacyTrackingDomains"] = ["example.com"]
precondition(!validManifest(changed))
changed = manifest; changed["NSPrivacyCollectedDataTypes"] = [["unexpected": true]]
precondition(!validManifest(changed))
let APIs = manifest["NSPrivacyAccessedAPITypes"] as! [[String: Any]]
changed = manifest; changed["NSPrivacyAccessedAPITypes"] = [APIs[0], APIs[0], APIs[2]]
precondition(!validManifest(changed))
var badAPIs = APIs
badAPIs[0]["NSPrivacyAccessedAPITypeReasons"] = ["CA92.1", "CA92.1"]
changed = manifest; changed["NSPrivacyAccessedAPITypes"] = badAPIs
precondition(!validManifest(changed))
badAPIs = APIs; badAPIs[0]["NSPrivacyAccessedAPITypeReasons"] = ["1C8F.1"]
changed = manifest; changed["NSPrivacyAccessedAPITypes"] = badAPIs
precondition(!validManifest(changed))
print("Privacy manifest tests passed: exact audited reasons, no collection/tracking declarations, eight rejection cases (\(manifestPath)).")
