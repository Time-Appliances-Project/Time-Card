/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

// Opt-in only. Core register reads and a reviewed zero-change source plan.
// Abort if another client changes the source; never apply a nonzero plan.
@main enum RemoteLiveCheck {
    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw RemoteConnectionError.invalid("Usage: remote-live-check user@host")
        }
        let keys = [RemoteConnectionPreferences.modeKey, "timeCardRemoteHost", "timeCardRemoteBridge"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } } }
        let monitor = RemoteCardMonitor(startTimer: false)
        monitor.allowControl = false // Exercise the diagnostic observer transport explicitly.
        defer { monitor.disconnect() }
        monitor.host = CommandLine.arguments[1]; monitor.bridge = RemoteEndpoint.defaultBridge
        monitor.setSelected(true)
        await monitor.connect()
        guard monitor.cardReady, !monitor.controlsEnabled else { throw RemoteConnectionError.invalid(monitor.errorMessage) }
        let service = monitor.selectedService, source = monitor.snapshot["clock"]["source"].display
        print("PASS desktop model connected in observe-only mode: \(monitor.snapshot["board"].display), service \(service ?? "nil"), ABI \(monitor.snapshot["abi"].display)")
        guard !monitor.beginEditor() else { throw RemoteConnectionError.invalid("Observe-only editor opened") }
        await monitor.captureProfile()
        guard monitor.records["profiles"]?.value["profile"]["settings"].items.isEmpty == false else { throw RemoteConnectionError.invalid("Profile capture failed: " + monitor.errorMessage) }
        await monitor.refresh()
        guard monitor.cardReady, monitor.history.count == 2 else { throw RemoteConnectionError.invalid("Persistent refresh failed: " + monitor.errorMessage) }
        print("PASS native profile capture and persistent core refresh; raw PHC remains unqualified")
        monitor.disconnect()
        monitor.allowControl = true
        await monitor.connect()
        guard monitor.cardReady, monitor.selectedService == service, monitor.beginEditor() else { throw RemoteConnectionError.invalid("Control session or target changed") }
        await monitor.prepare(.source, args: [source])
        guard monitor.review?.summary == "Apply 0 configuration change(s)", monitor.canApply("APPLY") else {
            await monitor.cancelEditor()
            throw RemoteConnectionError.invalid("Aborted: plan was not a reviewed zero-change operation. " + monitor.errorMessage)
        }
        await monitor.apply("APPLY")
        guard let report = monitor.records["timing"]?.value["report"], report["attemptedSettings"].int == 0,
              report["outcome"].string == "unchanged" else { throw RemoteConnectionError.invalid("Unexpected no-op report: " + monitor.errorMessage) }
        guard !monitor.canApply("APPLY") else { throw RemoteConnectionError.invalid("Consumed review remained usable") }
        print("PASS desktop review/apply round trip: unchanged, zero settings attempted, token consumed")
    }
}
