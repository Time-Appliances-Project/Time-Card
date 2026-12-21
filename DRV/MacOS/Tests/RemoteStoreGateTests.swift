/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main enum RemoteStoreGateTests {
    static func main() {
        let key = RemoteConnectionPreferences.modeKey, previous = UserDefaults.standard.object(forKey: RemoteConnectionPreferences.modeKey)
        defer { if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        UserDefaults.standard.set(true, forKey: key)
        precondition(!RemoteConnectionPreferences.available)
        precondition(!RemoteConnectionPreferences.initialRemote)
        print("PASS APP_STORE excludes SSH mode even with saved remote selection and launch-host arguments")
    }
}
