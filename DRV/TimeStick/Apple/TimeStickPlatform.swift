import Foundation

/// Host transport policy only. Device timing features still require the wire handshake.
enum TimeStickPlatform {
    #if targetEnvironment(macCatalyst) || os(macOS)
    static let isMacCatalyst = true
    #else
    static let isMacCatalyst = false
    #endif

    static func capabilities(macCatalyst: Bool) -> [String: Any] {
        ["platform": macCatalyst ? "macCatalyst" : "iOS",
         "packetDiagnostic": !macCatalyst, "inactiveMonitoring": macCatalyst]
    }

    static let packetDiagnosticUnavailable = "The Mac app cannot run the packet diagnostic because it requires privileged local UDP port 319. The hardware follower uses the device's timing service and does not require a local privileged port."

    enum ApplicationState { case active, inactive, background, unknown }
    enum SceneState { case foregroundActive, foregroundInactive, background, unattached, unknown }

    /// A deactivated Mac window can finish a finite run. A background application
    /// or disconnected scene cannot. The legacy window path supports AppDelegate apps.
    static func allowsHardwareWork(macCatalyst: Bool, application: ApplicationState,
                                   scenes: [SceneState], hasVisibleLegacyWindow: Bool) -> Bool {
        guard application == .active || application == .inactive else { return false }
        guard macCatalyst else { return application == .active }
        if scenes.isEmpty { return hasVisibleLegacyWindow }
        return scenes.contains(.foregroundActive) || scenes.contains(.foregroundInactive)
    }
}

#if canImport(UIKit)
import UIKit

@MainActor
enum TimeStickActivity {
    static var allowsHardwareWork: Bool {
        let app = UIApplication.shared
        let application: TimeStickPlatform.ApplicationState
        switch app.applicationState {
        case .active: application = .active
        case .inactive: application = .inactive
        case .background: application = .background
        @unknown default: application = .unknown
        }
        let scenes: [TimeStickPlatform.SceneState] = app.connectedScenes.map {
            switch $0.activationState {
            case .foregroundActive: return .foregroundActive
            case .foregroundInactive: return .foregroundInactive
            case .background: return .background
            case .unattached: return .unattached
            @unknown default: return .unknown
            }
        }
        return TimeStickPlatform.allowsHardwareWork(macCatalyst: TimeStickPlatform.isMacCatalyst,
            application: application, scenes: scenes,
            hasVisibleLegacyWindow: app.windows.contains { !$0.isHidden && $0.alpha > 0 })
    }
}

#endif
#if canImport(UIKit) || os(macOS)
/// Held during a hardware operation, including renewable PTP runs, then released.
@MainActor
final class TimeStickRunActivity {
    private var previousIdlePolicy: Bool?
    private var processActivity: NSObjectProtocol?

    var isHeld: Bool { previousIdlePolicy != nil || processActivity != nil }

    func begin() {
        #if targetEnvironment(macCatalyst) || os(macOS)
        if processActivity == nil {
            processActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiated,
                reason: "Time Stick hardware timing session")
        }
        #else
        if previousIdlePolicy == nil { previousIdlePolicy = UIApplication.shared.isIdleTimerDisabled }
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
    }

    func end() {
        #if targetEnvironment(macCatalyst) || os(macOS)
        if let processActivity { ProcessInfo.processInfo.endActivity(processActivity) }
        processActivity = nil
        #else
        if let previousIdlePolicy { UIApplication.shared.isIdleTimerDisabled = previousIdlePolicy }
        previousIdlePolicy = nil
        #endif
    }
}
#endif
