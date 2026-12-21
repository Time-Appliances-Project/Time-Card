import Foundation

@main enum StudioWindowsCheck {
    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw RemoteConnectionError.invalid("Provide a verified user@host") }
        let suite = "TimeCardStudioCheck." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let monitor = RemoteCardMonitor(defaults: prefs, startTimer: false)
        monitor.setSelected(true)
        monitor.host = CommandLine.arguments[1]
        monitor.bridge = RemoteEndpoint.windowsIMU
        monitor.reconnectAtLaunch = true
        await monitor.connect()
        guard monitor.connected, !monitor.controlsEnabled, monitor.cards.count == 2 else {
            print("Bridge unavailable or inventory changed", monitor.errorMessage, monitor.cards.count)
            exit(1)
        }
        let ids = monitor.cards.compactMap { $0["id"].string }
        for id in ids {
            await monitor.selectService(id)
            guard monitor.cardReady && !monitor.controlsEnabled, monitor.selectedService == id,
                  let before = monitor.timeFlowCrossTimestamp else {print("No paired sample", monitor.errorMessage); exit(2)}
            try await Task.sleep(for: .milliseconds(350))
            await monitor.refresh()
            guard let after = monitor.timeFlowCrossTimestamp, after.systemBefore > before.systemBefore,
                  after.cardSeconds > before.cardSeconds || (after.cardSeconds == before.cardSeconds && after.cardNanoseconds > before.cardNanoseconds)
              else {print("Clock did not advance"); exit(3)}
            print("PASS read-only",monitor.snapshot["board"].display,id,"PHC advancing",after.windowNS,"ns bracket")
        }
        guard let wiwi = monitor.cards.first(where: { $0["name"].display.contains("WiWi") })?["id"].string,
              let art = monitor.cards.first(where: { $0["name"].display.contains("Orolia") })?["id"].string else { exit(8) }
        await monitor.selectService(wiwi)
        guard monitor.canReadIMU, !monitor.controlsEnabled, monitor.imuPoints.isEmpty else {exit(9)}
        monitor.setWorkspace(.motion)
        try await Task.sleep(for:.seconds(6))
        let samples = monitor.imuPoints
        guard samples.count > 5, Set(samples.map { $0.sample.quaternion }).count > 1,
              samples.allSatisfy({$0.sample.valid && $0.sample.service == wiwi}) else {
            print("motion test failed",samples.count,monitor.imuError);exit(10)
        }
        print("PASS",samples.count,"changing WiWi motion samples",samples.last!.sample.chip)
        monitor.pauseIMU(true)
        try await Task.sleep(for:.milliseconds(500))
        guard monitor.imuPaused && monitor.imuPoints.isEmpty else {exit(11)}
        monitor.pauseIMU(false)
        try await Task.sleep(for:.milliseconds(1500))
        guard !monitor.imuPoints.isEmpty else {exit(12)}
        await monitor.selectService(art)
        try await Task.sleep(for:.milliseconds(600))
        guard monitor.selectedService==art && monitor.cardReady && !monitor.canReadIMU && monitor.imuPoints.isEmpty else {exit(13)}
        print("PASS pause, resume and Orolia isolation")
        await monitor.selectService(wiwi)
        try await Task.sleep(for:.milliseconds(1800))
        guard !monitor.imuPoints.isEmpty else {exit(14)}
        monitor.setWorkspace(.gnss)
        try await Task.sleep(for:.milliseconds(500))
        guard monitor.imuPoints.isEmpty else {exit(15)}
        print("PASS WiWi restart and cleanup on page change")
        for id in [wiwi,art] {
            await monitor.selectService(id)
            for page in ["leds","atomic","timing","fpga","uart","gnss","clock","flash","inventory","profile"] {
                monitor.setSection(page)
                await monitor.readSection()
                let d = monitor.section
                guard d["service"].string==id, d["workspace"].string==page, d["issues"].items.isEmpty else {
                    print(monitor.errorMessage,d["issues"]);exit(16)
                }
                if page=="atomic" && id==art { precondition(d["Oscillator"]["IsPresent"].bool==true) }
                if page=="timing" { precondition((d["Generator 1"]["IsPresent"].bool==true)==(id==wiwi)) }
                if page=="leds" { precondition((d["LED 0"]["IsPresent"].bool==true)==(id==wiwi)) }
            }
            print("PASS 10 workspaces",monitor.snapshot["board"].display)
        }
        monitor.setSection("leds")
        await monitor.selectService(wiwi)
        precondition(monitor.section == .null && monitor.canReviewWindows && !monitor.controlsEnabled)
        await monitor.changeWindowsMode()
        precondition(monitor.controlsEnabled && monitor.selectedService==wiwi && monitor.canEdit(.generator))
        for (action,args) in [(RemoteAction.generator,["1","1","1000000000","500000000","0","1","0","0"]),(.led,["0","64","64","64","16"]),(.sa53,[])] {
            precondition(monitor.beginEditor(for:action))
            await monitor.prepare(action,args:args)
            precondition(monitor.review != nil && !monitor.canApply("yes") && monitor.canApply("APPLY"))
            await monitor.cancelEditor()
            precondition(!monitor.editing && monitor.review==nil)
        }
        print("PASS explicit session, prepare and cancel on WiWi")
        monitor.disconnect()
        let second = RemoteCardMonitor(defaults:prefs, startTimer:false)
        second.setSelected(true)
        guard second.reconnectAtLaunch else {exit(4)}
        await second.connect()
        guard second.cardReady, second.selectedService == wiwi, !second.controlsEnabled else {print(second.errorMessage);exit(5)}
        print("PASS same card on reconnect", second.snapshot["board"].display)
        second.disconnect()
        second.host = "different.invalid"
        guard !second.reconnectAtLaunch else {exit(6)}
        print("PASS no reconnect on changed target")
    }
}
