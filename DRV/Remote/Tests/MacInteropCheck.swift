// SPDX-License-Identifier: BSD-3-Clause
import Foundation
import Darwin

@main enum MacInteropCheck {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        guard CommandLine.arguments.count == 3 else { throw RemoteConnectionError.invalid("Usage: MacInteropCheck user@host absolute-helper-path") }
        let keys = [RemoteConnectionPreferences.modeKey, "timeCardRemoteHost", "timeCardRemoteBridge"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } } }
        let monitor = RemoteCardMonitor(startTimer: false)
        defer { monitor.disconnect() }
        monitor.allowControl = false
        monitor.host = CommandLine.arguments[1]; monitor.bridge = CommandLine.arguments[2]; monitor.setSelected(true)
        print("Connecting to host helper")
        await monitor.connect()
        print("Connection returned, cards: \(monitor.cards.count), connected: \(monitor.connected)")
        guard monitor.connected else { throw RemoteConnectionError.invalid(monitor.errorMessage) }
        if monitor.cards.isEmpty { print("PASS authenticated helper connection; host reports no card"); return }
        for card in monitor.cards {
            guard let service = card["id"].string else { throw RemoteConnectionError.invalid("Invalid card inventory") }
            print("Selecting card \(service)")
            await monitor.selectService(service)
            guard monitor.cardReady, monitor.selectedService == service else { throw RemoteConnectionError.invalid(monitor.errorMessage) }
            let firstSeconds = monitor.snapshot["phc_seconds"].string, firstNS = monitor.snapshot["phc_nanoseconds"].int
            guard !monitor.controlsEnabled && !monitor.beginEditor() else { throw RemoteConnectionError.invalid("Observer opened control editor") }
            print("Refreshing selected card")
            await monitor.refresh()
            guard monitor.cardReady, monitor.selectedService == service, monitor.isFresh(),
                  monitor.snapshot["phc_seconds"].string != firstSeconds || monitor.snapshot["phc_nanoseconds"].int != firstNS else {
                throw RemoteConnectionError.invalid("PHC did not advance on the selected card")
            }
            print("PASS macOS client -> \(monitor.snapshot["platform"].display): \(monitor.snapshot["board"].display), card \(service), ABI \(monitor.snapshot["abi"].display), exact advancing raw PHC, read-only gate")
        }
    }
}
