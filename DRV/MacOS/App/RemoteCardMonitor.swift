/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Combine

struct RemoteRecord: Identifiable {
    let id = UUID()
    let value: RemoteJSON
    let received: Date
    let uptime: Double
}
struct RemoteTimingPoint: Identifiable {
    let id = UUID()
    let date: Date
    let roundTripMS: Double
    let sampleWindowNS: Double?
    let rawClockDifferenceSeconds: Double?
}

@MainActor final class RemoteCardMonitor: ObservableObject {
    typealias Factory = (RemoteEndpoint, Bool) throws -> any RemoteBridgeTransport
    @Published private(set) var selected = RemoteConnectionPreferences.initialRemote
    @Published var host: String
    @Published var bridge: String
    @Published var allowControl = true
    @Published private(set) var endpoint: RemoteEndpoint?
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var snapshot: RemoteJSON = .null
    @Published private(set) var selectedService: String?
    @Published private(set) var records: [String: RemoteRecord] = [:]
    @Published private(set) var history: [RemoteTimingPoint] = []
    @Published private(set) var review: RemoteReview?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastUptime: Double?
    @Published private(set) var roundTripMS: Double?
    @Published private(set) var message = "Choose a remote Time Card host and connect."
    @Published private(set) var errorMessage = ""
    @Published private(set) var log: [String] = []
    @Published private(set) var editing = false
    @Published private(set) var hardwareSession: RemoteSessionStatus?
    @Published private(set) var sessionHistory = RemoteSessionHistory()
    @Published private(set) var stoppingSession = false
    private var reviewSessionID: String?
    private var pendingOperation: String?
    @Published private(set) var imuPoints: [WindowsIMUPoint] = []
    @Published private(set) var imuError = ""
    @Published private(set) var imuPaused = false
    private var imuTask: Task<Void, Never>?
    private var imuEpoch = UUID()
    var hasIMUProtocol: Bool {
        snapshot["platform"].string == "windows" && snapshot["features"].items.contains(.string("imu-read-v1"))
    }
    var canReadIMU: Bool {
        cardReady && isWindowsHost && hasIMUProtocol && supports("Fused IMU") && (!sessionControl || hasWorkspaces)
    }
    func pauseIMU(_ paused: Bool) {
        resetIMU()
        imuPaused = paused
        syncIMU()
    }
    private func resetIMU() {
        imuEpoch = UUID()
        imuTask?.cancel()
        imuTask = nil
        imuPoints.removeAll()
        imuError = ""
        imuPaused = false
    }
    private func syncIMU() {
        guard workspace == .motion, canReadIMU else {
            if imuTask != nil || !imuPoints.isEmpty || !imuError.isEmpty { resetIMU() }
            return
        }
        guard !imuPaused, imuTask == nil, let transport, let service = selectedService else { return }
        let epoch = imuEpoch
        let request = RemoteJSON.object(["op": .string("imu-read"), "service": .string(service)])
        // The SSH transport serializes all reads. Keep one motion request in flight
        // and leave the service picker responsive while the sensor bus is busy.
        imuTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                let start = ProcessInfo.processInfo.systemUptime
                let result = await Task.detached(priority: .utility) { () -> Result<RemoteJSON, Error> in
                    Result { try transport.request(request) }
                }.value
                guard let self, !Task.isCancelled, self.imuEpoch == epoch, self.workspace == .motion,
                      self.selectedService == service, self.canReadIMU else { return }
                let now = ProcessInfo.processInfo.systemUptime
                switch result {
                case .failure(let error):
                    self.fail(error.localizedDescription, fatal: true)
                    return
                case .success(let frame):
                    let data = frame["data"]
                    if frame["ok"].bool == true && data["service"].string != service {
                        self.fail("IMU response belongs to a different card. Reconnect to resume.", fatal: true)
                        return
                    }
                    if frame["protocol"].int == 1, frame["ok"].bool == true,
                       let reading = data.decode(WindowsIMUReading.self), reading.valid, now - start < 1.5 {
                        failures = 0
                        self.imuError = ""
                        self.imuPoints.append(.init(id: now, sample: reading))
                        self.imuPoints.removeAll { now - $0.id > 60 }
                        if self.imuPoints.count > 240 { self.imuPoints.removeFirst(self.imuPoints.count - 240) }
                    } else {
                        failures += 1
                        if failures >= 4 {
                            self.imuPoints.removeAll()
                            self.imuError = RemoteJSON.clean(frame["error"].string ?? "No recent valid IMU report.")
                            self.imuPaused = true
                            self.imuTask = nil
                            return
                        }
                    }
                }
                // The Windows BNO08x driver requests reports every 250 ms.
                do { try await Task.sleep(for: .milliseconds(failures > 0 ? 400 : 225)) }
                catch { return }
            }
        }
    }
    @Published private(set) var section: RemoteJSON = .null
    @Published private(set) var sectionReceived: Date?
    private var sectionName: String?
    private var nextSection = 0.0
    private var sectionEpoch = UUID()
    @Published private(set) var skyRunning = false
    @Published private(set) var skyRecord: RemoteRecord?
    @Published private(set) var skyError = ""
    // A pause or failed attempt lasts until Resume or a new visit to GNSS.
    private var skyPaused = false
    private var skyEpoch = UUID()
    private var nextSkyRead = 0.0
    private var skyMisses = 0
    var canReadSky: Bool {
        hasWorkspaces && cardReady && sectionName == "gnss" && supports("GNSS") &&
            snapshot["features"].items.contains(.string("gnss-sky-v1"))
    }
    func pauseSky() {
        skyPaused = true
        stopSky()
    }
    private func stopSky() {
        skyEpoch = UUID()
        skyRunning = false
    }
    func startSky() async {
        guard canReadSky, !skyRunning, !busy, !editing, !sessionActive else { return }
        skyPaused = false
        skyRunning = true
        skyMisses = 0
        skyError = ""
        nextSkyRead = 0
        await readSkyIfDue()
    }
    private func readSkyIfDue() async {
        guard skyRunning, canReadSky, !busy, !editing, !sessionActive, let id = selectedService,
              ProcessInfo.processInfo.systemUptime >= nextSkyRead else { return }
        let epoch = skyEpoch
        let result = await rpc(["op": .string("workspace"), "service": .string(id),
                                "workspace": .string("gnss-sky")])
        guard epoch == skyEpoch, canReadSky, selectedService == id else { return }
        guard let result else {
            skyError = errorMessage.isEmpty ? "No satellite data. Check the receiver and try again." : errorMessage
            pauseSky()
            return
        }
        let data = result["sky"]
        guard result["service"].string == id, result["workspace"].string == "gnss-sky",
              result["cap"]["BoardProfile"].int == snapshot["board_profile"].int,
              data["port"].int == 0 else {
            fail("Unexpected satellite source. Reconnect to continue.", fatal: true)
            return
        }
        if data["waiting"].bool == true || (skyRecord != nil && data["epoch"].int == skyRecord?.value["epoch"].int) {
            skyMisses += 1
            nextSkyRead = ProcessInfo.processInfo.systemUptime + 2
            if skyMisses >= 3 {
                pauseSky()
                skyError = "No fresh NAV-SAT data. Check receiver output and close competing UART readers before retrying."
            } else {
                skyError = "Waiting for a fresh satellite report on UART 0."
            }
            return
        }
        guard let timeOfWeek = data["epoch"].int, (0..<604800000).contains(timeOfWeek),
              case .array(let entries) = data["satellites"], entries.count <= 255 else {
            skyError = "Invalid satellite report. Check the receiver and try again."
            pauseSky()
            return
        }
        skyMisses = 0
        skyError = ""
        skyRecord = .init(value: data, received: Date(), uptime: ProcessInfo.processInfo.systemUptime)
        nextSkyRead = ProcessInfo.processInfo.systemUptime + 5
    }
    var hasWorkspaces: Bool {
        isWindowsHost && snapshot["platform"].string == "windows" &&
            snapshot["features"].items.contains(.string("workspaces-v1"))
    }
    var canReviewWindows: Bool {
        cardReady && hasWorkspaces && bridge == RemoteEndpoint.windowsIMU &&
            snapshot["features"].items.contains(.string("review-v1"))
    }
    func setSection(_ name: String?) {
        guard name != sectionName else { return }
        sectionName = name
        skyPaused = false
        resetSection()
    }
    private func resetSection() {
        stopSky()
        skyRecord = nil
        skyError = ""
        sectionEpoch = UUID()
        section = .null
        sectionReceived = nil
        nextSection = 0
    }
    func readSection() async {
        guard hasWorkspaces, cardReady, let id = selectedService, let name = sectionName,
              !busy, !editing else { return }
        let epoch = sectionEpoch
        nextSection = ProcessInfo.processInfo.systemUptime + 3
        let result = await rpc(["op": .string("workspace"), "service": .string(id), "workspace": .string(name)])
        guard epoch == sectionEpoch, cardReady, selectedService == id else { return }
        guard let result else { section = .null; sectionReceived = nil; return }
        guard result["service"].string == id, result["workspace"].string == name,
              result["cap"]["BoardProfile"].int == snapshot["board_profile"].int else {
            fail("Remote workspace identity changed. Reconnect to continue.", fatal: true)
            return
        }
        section = result
        sectionReceived = Date()
        // Wait for the selected card to confirm the workspace before reading UART 0.
        if name == "gnss", !skyPaused, !skyRunning, isFresh() {
            await startSky()
        }
    }
    // Only an explicit user request opens a reviewed Windows session. The
    // flag is never persisted or reused by a later automatic reconnect.
    func changeWindowsMode() async {
        guard canReviewWindows, !busy, !editing, let id = selectedService, endpoint == currentTarget else { return }
        let enable = !sessionControl
        let previous = records["atomic"]
        let serial = snapshot["serial"].string
        let original = endpoint
        disconnect()
        await openConnection(windowsReview: enable, pinned: id)
        // Keep a dated, explicitly requested snapshot when relocking the same
        // card. Never carry a response across cards, hosts or a normal reconnect.
        if !enable, cardReady, !sessionControl, endpoint == original, selectedService == id,
           let serial, !serial.isEmpty, snapshot["serial"].string == serial,
           let previous, previous.value["service"].string == id, previous.value["operation"].string == "sa53" {
            records["atomic"] = previous
        }
    }
    private var workspace: RemoteMonitorWorkspace?
    private var automaticSessionID: String?
    private var automaticPaused = false
    private var nextAutomaticRead = 0.0
    private var resumeAfterEditor = false
    private var generation = UUID()
    private var transport: (any RemoteBridgeTransport)?
    private var sessionControl = false
    private let preferences: UserDefaults
    private var currentTarget: RemoteEndpoint { .init(host: host, bridge: bridge) }
    @Published private var launchProfile: [String: String]
    var reconnectAtLaunch: Bool {
        get { launchProfile["host"] == host && launchProfile["bridge"] == bridge && currentTarget.windowsHelper }
        set {
            launchProfile = newValue ? ["host": host, "bridge": bridge] : [:]
            preferences.set(launchProfile, forKey: "studioLaunchProfile")
            if newValue, let service = selectedService, cardReady { rememberCard(service) }
        }
    }
    private func rememberCard(_ service: String) {
        guard reconnectAtLaunch, endpoint == currentTarget, cardReady, launchProfile["service"] != service else { return }
        launchProfile["service"] = service
        preferences.set(launchProfile, forKey: "studioLaunchProfile")
    }
    var isWindowsHost: Bool { currentTarget.windowsHelper }
    private let factory: Factory
    private var timer: Timer?

    init(defaults: UserDefaults = .standard, startTimer: Bool = true,
         factory: @escaping Factory = { try RemoteSSHTransport(endpoint: $0, control: $1) }) {
        preferences = defaults
        launchProfile = defaults.dictionary(forKey: "studioLaunchProfile") as? [String: String] ?? [:]
        host = RemoteConnectionPreferences.launchHost ?? defaults.string(forKey: "timeCardRemoteHost") ?? ""
        bridge = defaults.string(forKey: "timeCardRemoteBridge") ?? RemoteEndpoint.defaultBridge
        self.factory = factory
        if startTimer {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    await self?.tick()
                }
            }
        }
    }
    deinit { imuTask?.cancel(); timer?.invalidate(); transport?.close() }

    var cardReady: Bool { connected && snapshot["connected"].bool == true && selectedService != nil }
    var controlsEnabled: Bool { cardReady && sessionControl }
    var sessionActive: Bool { connected && hardwareSession?.active == true }
    var supportsSessions: Bool { snapshot["features"].items.contains(.string("sessions-v1")) }
    var supportsMonitoring: Bool { snapshot["features"].items.contains(.string("monitoring-v1")) }
    var supportsProfiles: Bool { snapshot["platform"].string == nil || snapshot["features"].items.contains(.string("profiles-v1")) }
    var ownsAutomaticSession: Bool { sessionActive && hardwareSession?.id == automaticSessionID }
    func canEdit(_ action: RemoteAction) -> Bool {
        guard controlsEnabled, !busy, !editing, !stoppingSession else { return false }
        if case .array(let advertised) = snapshot["actions"], !advertised.contains(.string(action.rawValue)) { return false }
        if action.isRoutineMonitoring && !supportsMonitoring { return false }
        if action.startsSession { return supportsSessions && (!sessionActive || ownsAutomaticSession) }
        if action == .serialSend { return sessionActive && hardwareSession?.kind == .serial && hardwareSession?.state == "running" }
        return !sessionActive || ownsAutomaticSession
    }
    func tick() async {
        guard connected, !busy, !stoppingSession else { return }
        if !editing { await updateAutomaticMonitoring() }
        if skyRunning && isFresh() { await readSkyIfDue() }
        if !editing && ProcessInfo.processInfo.systemUptime >= nextSection && isFresh() {
            await readSection()
        }
        guard connected, !busy, !stoppingSession else { return }
        if sessionActive {
            // Keep acquisition alive during a TX review. It has a separate,
            // target/session-bound gate and does not block cached telemetry.
            if !editing && ProcessInfo.processInfo.systemUptime - (lastUptime ?? 0) >= 2 { await refresh() }
            else { await readSession() }
        } else if !editing && ProcessInfo.processInfo.systemUptime - (lastUptime ?? 0) >= 2 { await refresh() }
    }
    var cards: [RemoteJSON] { snapshot["cards"].items }
    var timeFlowCrossTimestamp: TimeFlowCrossTimestamp? { Self.crossTimestamp(snapshot) }
    private static func crossTimestamp(_ data: RemoteJSON) -> TimeFlowCrossTimestamp? {
        .init(cardSeconds: data["phc_seconds"].string.flatMap(UInt64.init),
              cardNanoseconds: data["phc_nanoseconds"].int.flatMap(UInt32.init(exactly:)),
              systemBefore: data["system_before_ns"].string.flatMap(UInt64.init),
              systemAfter: data["system_after_ns"].string.flatMap(UInt64.init))
    }
    func supports(_ name: String) -> Bool { snapshot["capabilities"].items.contains(.string(name)) }
    func isFresh(at uptime: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard connected, let lastUptime else { return false }
        return (0...6).contains(uptime - lastUptime)
    }
    var status: String {
        if !connected { return busy ? "Connecting" : "Disconnected" }
        if !cardReady { return "SSH connected; select an available card" }
        return isFresh() ? "Connected" : "Connected · telemetry stale / paused"
    }
    func setSelected(_ value: Bool) {
        guard RemoteConnectionPreferences.available || !value else { return }
        if !value { disconnect(reason: "Switched to local hardware.") }
        else if !selected { message = "Remote mode selected. Connect to refresh the remote card." }
        selected = value
        preferences.set(value, forKey: RemoteConnectionPreferences.modeKey)
    }
    private func clearData() {
        resetSection()
        resetIMU()
        snapshot = .null; selectedService = nil; records = [:]; history = []
        lastUpdated = nil; lastUptime = nil; roundTripMS = nil; review = nil
        hardwareSession = nil; sessionHistory = .init(); reviewSessionID = nil
        automaticSessionID = nil; automaticPaused = false; nextAutomaticRead = 0
        resumeAfterEditor = false
    }
    func disconnect(reason: String = "Disconnected. Reconnect explicitly to resume.") {
        resetSection()
        resetIMU()
        let applying = pendingOperation == "apply"
        let hadSession = sessionActive
        generation = UUID()
        transport?.close(); transport = nil
        connected = false; busy = false; editing = false; review = nil; sessionControl = false
        stoppingSession = false; reviewSessionID = nil
        pendingOperation = nil
        resumeAfterEditor = false
        message = reason + (applying ? " A reviewed hardware operation was in flight; its outcome may be unknown. Inspect before retrying." : "")
        if hadSession { message += " Remote cleanup is requested by closing SSH input. If the channel is lost, acquisition expires after 20 seconds without a heartbeat. Stop completion is not yet confirmed." }
        appendLog(message)
    }
    func connect() async { await openConnection(windowsReview: false, pinned: nil) }
    private func openConnection(windowsReview: Bool, pinned: String?) async {
        guard selected, RemoteConnectionPreferences.available, !busy, !connected else { return }
        clearData(); errorMessage = ""
        let target = RemoteEndpoint(host: host.trimmingCharacters(in: .whitespacesAndNewlines), bridge: bridge)
        do {
            try target.validate()
            transport?.close()
            let control = target.windowsHelper ? (windowsReview && target.bridge == RemoteEndpoint.windowsIMU) : allowControl
            transport = try factory(target, control)
            generation = UUID(); endpoint = target; sessionControl = control
            host = target.host
            preferences.set(target.host, forKey: "timeCardRemoteHost")
            preferences.set(target.bridge, forKey: "timeCardRemoteBridge")
            message = "Connecting to \(target.host)…"
            appendLog(message)
            var request: [String: RemoteJSON] = ["op": .string("snapshot")]
            if let pinned {
                selectedService = pinned
                request["service"] = .string(pinned)
            } else if reconnectAtLaunch, let saved = launchProfile["service"], UInt64(saved) != nil {
                selectedService = saved
                request["service"] = .string(saved)
            }
            if let data = await rpc(request) {
                if windowsReview && (data["control"].bool != true || data["service"].string != pinned ||
                    !data["features"].items.contains(.string("review-v1"))) {
                    fail("The bridge did not confirm reviewed access for the selected card.", fatal: true)
                    return
                }
                connected = true
                acceptSnapshot(data)
                if connected {
                    message = control ? "Connected. Configuration changes require confirmation." : "Connected for read-only monitoring."
                    if reconnectAtLaunch { preferences.set(true, forKey: RemoteConnectionPreferences.modeKey) }
                }
            }
        } catch { fail(error.localizedDescription, fatal: true) }
    }
    func refresh() async {
        guard connected, !busy, !editing else { return }
        var request: [String: RemoteJSON] = ["op": .string("snapshot")]
        if let selectedService { request["service"] = .string(selectedService) }
        if let data = await rpc(request) { acceptSnapshot(data) }
    }
    func selectService(_ service: String) async {
        guard connected, !busy, !editing, !sessionActive, cards.contains(where: { $0["id"].string == service }) else { return }
        generation = UUID(); clearData(); selectedService = service
        appendLog("Selected remote service \(service).")
        await refresh()
    }
    private func acceptSnapshot(_ data: RemoteJSON) {
        guard data["connected"].bool != nil, case .array(let cards) = data["cards"], cards.count <= 128,
              cards.allSatisfy({ card in
                  card["id"].string.flatMap(UInt64.init) != nil && card["name"].string != nil
              }), Set(cards.compactMap { $0["id"].string }).count == cards.count else {
            fail("Invalid card discovery response.", fatal: true); return
        }
        if data["connected"].bool == true {
            guard let service = data["service"].string, UInt64(service) != nil,
                  selectedService == nil || selectedService == service,
                  data["cards"].items.contains(where: { $0["id"].string == service }),
                  let seconds = data["phc_seconds"].string, UInt64(seconds) != nil,
                  let ns = data["phc_nanoseconds"].int, (0..<1_000_000_000).contains(ns) else {
                fail("Remote card identity or timestamp mismatch. Reconnect explicitly.", fatal: true); return
            }
            selectedService = service
        } else {
            // Never silently retarget if a selected driver service disappears.
            resetSection()
            records = [:]; review = nil; history = []
            if sessionActive { fail("Selected card disappeared during acquisition. Reconnect explicitly.", fatal: true); return }
        }
        snapshot = data
        syncIMU()
        if let service = selectedService, cardReady { rememberCard(service) }
        lastUpdated = Date(); lastUptime = ProcessInfo.processInfo.systemUptime
        if data["connected"].bool == true, let roundTripMS {
            history.append(.init(date: Date(), roundTripMS: roundTripMS, sampleWindowNS: data["sample_window_ns"].double,
                                 rawClockDifferenceSeconds: Self.crossTimestamp(data)?.rawDifferenceSeconds))
            if history.count > 180 { history.removeFirst(history.count - 180) }
        }
    }
    func beginEditor(for action: RemoteAction? = nil) -> Bool {
        guard controlsEnabled, !busy, !editing else { return false }
        if let action { guard canEdit(action) else { return false } }
        else if sessionActive { return false }
        editing = true; review = nil; reviewSessionID = nil; errorMessage = ""
        return true
    }
    func cancelEditor() async {
        guard !busy else { return }
        let currentGeneration = generation
        let hadReview = review != nil
        review = nil; reviewSessionID = nil
        if hadReview, connected { _ = await rpc(["op": .string("cancel")]) }
        guard generation == currentGeneration else { return }
        editing = false
        resumeMonitoringAfterEditor()
    }
    func prepare(_ action: RemoteAction, args: [String], profile: RemoteJSON? = nil) async {
        guard controlsEnabled, editing, !busy, let endpoint, let selectedService else { return }
        review = nil; reviewSessionID = nil
        guard (!action.startsSession || supportsSessions),
              !sessionActive || (action == .serialSend && hardwareSession?.kind == .serial && hardwareSession?.state == "running"),
              action != .serialSend || sessionActive else {
            fail("Stop the active acquisition first, or select its reviewed serial transmit operation.", fatal: false); return
        }
        guard args.count == action.fields.count, args.allSatisfy({ !$0.isEmpty && $0.utf8.count <= action.maximumArgumentBytes }) else {
            fail("Complete every field within its \(action.maximumArgumentBytes)-byte limit.", fatal: false); return
        }
        var request: [String: RemoteJSON] = ["op": .string("prepare"), "service": .string(selectedService),
            "action": .string(action.rawValue), "args": .array(args.map(RemoteJSON.string))]
        if let profile { request["profile"] = profile }
        if action == .serialSend { request["session"] = .string(hardwareSession!.id); reviewSessionID = hardwareSession!.id }
        let started = ProcessInfo.processInfo.systemUptime
        guard let data = await rpc(request) else { return }
        do { review = try RemoteReview(data: data["review"], endpoint: endpoint, service: selectedService, generation: generation, started: started) }
        catch { fail(error.localizedDescription, fatal: true) }
    }
    func canApply(_ typed: String, at now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        controlsEnabled && !busy && editing && !stoppingSession &&
        (reviewSessionID == nil || (sessionActive && hardwareSession?.id == reviewSessionID && hardwareSession?.state == "running")) &&
        review?.permits(typed: typed, endpoint: endpoint, service: selectedService, generation: generation, now: now) == true
    }
    func setWorkspace(_ value: RemoteMonitorWorkspace?) {
        guard workspace != value else { return }
        resetIMU()
        workspace = value; automaticPaused = false; nextAutomaticRead = 0
        syncIMU()
    }
    func pauseMonitoringForEditor() async {
        guard ownsAutomaticSession else { return }
        let currentGeneration = generation
        await stopSession()
        if generation == currentGeneration && hardwareSession?.state == "stopped" { resumeAfterEditor = true }
    }
    private func resumeMonitoringAfterEditor() {
        if resumeAfterEditor { automaticPaused = false; nextAutomaticRead = 0; resumeAfterEditor = false }
    }
    func performMonitoring(_ action: RemoteAction, args: [String], automatic: Bool = false) async {
        guard action.isRoutineMonitoring, controlsEnabled, supportsMonitoring,
              !busy, !stoppingSession, !sessionActive, review == nil, let selectedService else { return }
        let currentGeneration = generation
        let result = await rpc(["op": .string("monitor"), "service": .string(selectedService),
            "action": .string(action.rawValue), "args": .array(args.map(RemoteJSON.string))])
        guard generation == currentGeneration else { return }
        if let result {
            storeRecord(result)
            if automatic && action.startsSession { automaticSessionID = hardwareSession?.id }
        } else if automatic { automaticPaused = true }
        if !automatic {
            editing = false
            if !action.startsSession, result != nil { resumeMonitoringAfterEditor() }
            else { automaticPaused = true; resumeAfterEditor = false }
        }
    }
    private func updateAutomaticMonitoring() async {
        guard controlsEnabled, supportsMonitoring else { return }
        let currentGeneration = generation
        // Only page-owned sessions are stopped automatically. An explicitly
        // opened serial console remains owned by its user until Stop.
        if ownsAutomaticSession, workspace?.action.rawValue != "session-" + (hardwareSession?.kind.rawValue ?? "") {
            await stopSession(pauseAutomatic: false)
            guard generation == currentGeneration, !sessionActive, hardwareSession?.state == "stopped" else { return }
        }
        guard !sessionActive, hardwareSession?.state != "failed", !automaticPaused, let workspace, supports(workspace.capability),
              workspace != .atomic || [1, 2, 6].contains(snapshot["board_profile"].int ?? -1),
              ProcessInfo.processInfo.systemUptime >= nextAutomaticRead else { return }
        // One attempt per live workspace. Failures need an explicit retry or
        // page change, never an unbounded reacquisition loop.
        nextAutomaticRead = workspace.action.startsSession ? .infinity : ProcessInfo.processInfo.systemUptime + 10
        await performMonitoring(workspace.action, args: workspace.arguments, automatic: true)
    }
    func apply(_ typed: String) async {
        guard canApply(typed), let pending = review else { return }
        let currentGeneration = generation
        review = nil // Consume before sending. No double-click, reuse or automatic retry.
        if let data = await rpc(["op": .string("apply"), "service": .string(pending.service), "token": .string(pending.token)]) {
            if isWindowsHost {
                guard data["service"].string == pending.service else {
                    fail("Unexpected remote operation target. Verify hardware before retrying.", fatal: true)
                    editing = false
                    return
                }
                nextSection = 0
            }
            storeRecord(data)
            guard connected else { editing = false; return }
            if data["successful"].bool == false {
                fail("Remote operation reported an incomplete or failed result. Inspect the report before another change.", fatal: false)
            } else { message = "Remote operation completed. Inspect the returned readback."; appendLog(message) }
        }
        guard generation == currentGeneration else { return }
        editing = false
        resumeMonitoringAfterEditor()
    }
    func captureProfile() async {
        guard cardReady, supportsProfiles, !busy, !editing, !sessionActive, let selectedService else { return }
        if let data = await rpc(["op": .string("profile-capture"), "service": .string(selectedService)]) {
            storeRecord(data); message = "Remote native profile captured. Export to save it."
        }
    }
    private func storeRecord(_ data: RemoteJSON) {
        if data["page"].string == "session" { acceptSession(data["session"], starting: true); return }
        guard let page = data["page"].string, ["timing", "sma", "profiles", "leds", "motion", "sensors", "gnss", "serial", "atomic"].contains(page) else {
            fail("Unexpected operation result. Inspect remote hardware before retrying.", fatal: true); return
        }
        records[page] = .init(value: data, received: Date(), uptime: ProcessInfo.processInfo.systemUptime)
    }
    func readSession() async {
        guard sessionActive, !busy, let session = hardwareSession else { return }
        if let data = await rpc(["op": .string("session-read"), "service": .string(session.service), "session": .string(session.id)]) {
            acceptSession(data["session"])
        }
    }
    func stopSession(pauseAutomatic: Bool = true) async {
        guard sessionActive, !busy, !stoppingSession, let session = hardwareSession else { return }
        if pauseAutomatic { automaticPaused = true }
        let currentGeneration = generation
        stoppingSession = true; review = nil; reviewSessionID = nil
        if let data = await rpc(["op": .string("session-stop"), "service": .string(session.service), "session": .string(session.id)]) {
            acceptSession(data["session"])
        }
        guard generation == currentGeneration else { return }
        stoppingSession = false
    }
    private func acceptSession(_ value: RemoteJSON, starting: Bool = false) {
        do {
            guard let selectedService else { throw RemoteConnectionError.invalid("Remote service is unavailable.") }
            let next = try RemoteSessionStatus(value, service: selectedService)
            if starting {
                guard !sessionActive else { throw RemoteConnectionError.invalid("Unexpected session replacement.") }
                sessionHistory = .init()
            } else {
                guard let previous = hardwareSession, next.id == previous.id, next.kind == previous.kind,
                      next.sequence >= previous.sequence, next.elapsedSeconds >= previous.elapsedSeconds,
                      previous.active || !next.active else { throw RemoteConnectionError.invalid("Remote session identity or sequence changed.") }
            }
            hardwareSession = next
            if next.kind == .atomic, value["data"]["atomic"] != .null {
                records["atomic"] = .init(value: value["data"], received: Date(), uptime: ProcessInfo.processInfo.systemUptime)
            }
            sessionHistory.ingest(value["samples"].items)
            if !next.active { review = nil; reviewSessionID = nil }
            message = value["message"].display
        } catch { fail(error.localizedDescription, fatal: true) }
    }
    func reportFileError(_ error: Error) { fail(error.localizedDescription, fatal: false) }
    private func appendLog(_ text: String) {
        log.append(Date().formatted(date: .omitted, time: .standard) + "  " + (endpoint?.host ?? "Remote") + "  " + RemoteJSON.clean(text))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }
    private func fail(_ error: String, fatal: Bool) {
        errorMessage = RemoteJSON.clean(error)
        appendLog(errorMessage)
        if fatal {
            resetSection()
            resetIMU()
            let hadSession = sessionActive
            let applying = pendingOperation == "apply"
            transport?.close(); transport = nil; connected = false; review = nil
            sessionControl = false; message = "Connection stopped. Reconnect explicitly; no operation was retried."
            if applying { message += " The reviewed hardware operation may have an unknown outcome. Inspect before retrying." }
            if hadSession { message += " Acquisition cleanup is not confirmed. Closing SSH requests cleanup; a missing heartbeat expires acquisition after 20 seconds, but host/network failure can delay cleanup." }
        }
    }
    private func rpc(_ fields: [String: RemoteJSON]) async -> RemoteJSON? {
        guard !busy, let transport else { return nil }
        busy = true; errorMessage = ""; pendingOperation = fields["op"]?.string
        let currentGeneration = generation, started = ProcessInfo.processInfo.systemUptime
        defer { if generation == currentGeneration { pendingOperation = nil } }
        let result = await Task.detached(priority: .utility) { () -> Result<RemoteJSON, Error> in
            Result { try transport.request(.object(fields)) }
        }.value
        guard generation == currentGeneration else { return nil }
        busy = false
        if fields["op"] == .string("snapshot") { roundTripMS = (ProcessInfo.processInfo.systemUptime - started) * 1_000 }
        switch result {
        case .success(let response):
            guard response["protocol"].int == 1, let ok = response["ok"].bool else {
                fail("Invalid bridge protocol.", fatal: true); return nil
            }
            if !ok { fail(response["error"].string ?? "Remote operation failed.", fatal: false); return nil }
            guard case .object = response["data"] else { fail("Invalid bridge data.", fatal: true); return nil }
            return response["data"]
        case .failure(let error): fail(error.localizedDescription, fatal: true); return nil
        }
    }
}
