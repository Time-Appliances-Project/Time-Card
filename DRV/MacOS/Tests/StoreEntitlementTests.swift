/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

func plist(_ path: String) throws -> [String: Any] {
    try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil) as! [String: Any]
}
let host = try plist("App/TimeCardAppStore.entitlements")
let driver = try plist("Driver/TimeCardAppStoreDriver.entitlements")
let developmentHost = try plist("App/TimeCardMacOS.entitlements")
let developmentDriver = try plist("Driver/TimeCardDriver.entitlements")

// Exact allowlists fail if a future edit adds broad exceptions or privileges.
let hostKeys: Set<String> = ["com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-write",
    "com.apple.security.device.usb", "com.apple.security.network.client", "com.apple.security.network.server",
    "com.apple.security.device.serial", "com.apple.developer.driverkit.userclient-access", "com.apple.developer.system-extension.install"]
precondition(Set(host.keys) == hostKeys)
for key in hostKeys where key != "com.apple.developer.driverkit.userclient-access" { precondition(host[key] as? Bool == true) }
precondition(host["com.apple.developer.driverkit.userclient-access"] as? [String] == ["org.opentimeserver.timecard.macos.driver"])
precondition(Set(driver.keys) == ["com.apple.security.app-sandbox", "com.apple.developer.driverkit", "com.apple.developer.driverkit.transport.pci"])
precondition(driver["com.apple.security.app-sandbox"] as? Bool == true && driver["com.apple.developer.driverkit"] as? Bool == true)
precondition(NSArray(array: driver["com.apple.developer.driverkit.transport.pci"] as! [[String: Any]]) ==
    NSArray(array: developmentDriver["com.apple.developer.driverkit.transport.pci"] as! [[String: Any]]))
let pci = driver["com.apple.developer.driverkit.transport.pci"] as! [[String: Any]]
precondition(pci.count == 1 && Set(pci[0].keys) == ["IOPCIPrimaryMatch"])
let matches = (pci[0]["IOPCIPrimaryMatch"] as! String).split(separator: " ").map(String.init)
precondition(matches.count == 7 && Set(matches) == ["0x04001d9b", "0x100818d4", "0xa0001ad7", "0x0400ad5a", "0x0410ad5a", "0x0420ad5a", "0x10082163"])
precondition(developmentHost["com.apple.security.app-sandbox"] == nil)
precondition(developmentDriver["com.apple.security.app-sandbox"] == nil)
let overlay = try String(contentsOfFile: "Configuration/AppStore.xcconfig", encoding: .utf8)
precondition(overlay.contains("CODE_SIGN_ENTITLEMENTS[sdk=macosx*] = App/TimeCardAppStore.entitlements"))
precondition(overlay.contains("CODE_SIGN_ENTITLEMENTS[sdk=driverkit*] = Driver/TimeCardAppStoreDriver.entitlements"))
precondition(overlay.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=macosx*] = $(inherited) APP_STORE"))
precondition(overlay.contains("ENABLE_APP_SANDBOX[sdk=driverkit*] = YES"))
precondition(overlay.contains("CURRENT_PROJECT_VERSION[sdk=macosx*] = 98"))
let metaOverlay = try String(contentsOfFile: "Configuration/AppStoreMeta.xcconfig", encoding: .utf8)
precondition(metaOverlay.contains("CURRENT_PROJECT_VERSION[sdk=macosx*] = 101"))
precondition(metaOverlay.contains("CURRENT_PROJECT_VERSION[sdk=driverkit*] = 32"))
precondition(metaOverlay.contains("TIMECARD_META_ONLY=1"))
print("Store entitlement tests passed: exact sandbox allowlists, matching driver identities, SDK separation and seven exact PCI IDs.")
