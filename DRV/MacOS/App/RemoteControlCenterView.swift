/* SPDX-License-Identifier: BSD-3-Clause */
import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

struct RemoteConnectionBar: View {
    @EnvironmentObject private var remote: RemoteCardMonitor
    let selectMode: (Bool) -> Void
    @State private var settings = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Connection", selection: Binding(get: { remote.selected }, set: selectMode)) {
                    Text("Local").tag(false)
                    Text("Remote Time Card").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 215).disabled(remote.busy || remote.editing || remote.sessionActive)
                if remote.selected {
                    Image(systemName: "network").foregroundStyle(.secondary)
                    TextField("Host name or user@address", text: $remote.host)
                        .textFieldStyle(.roundedBorder).frame(minWidth: 160, maxWidth: 300)
                        .disabled(remote.connected || remote.busy)
                        .onSubmit { Task { await remote.connect() } }
                    Button(remote.connected || remote.busy ? "Disconnect" : "Connect") {
                        if remote.connected || remote.busy { remote.disconnect() }
                        else { Task { await remote.connect() } }
                    }.keyboardShortcut("k", modifiers: [.command, .shift])
                    Button { settings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                        .help("Remote connection settings")
                        .popover(isPresented: $settings) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Remote connection").font(.headline)
                                Text("Host-specific hardware helper over your existing SSH keys. Password prompts and first-use host trust must be completed in Terminal before connecting.")
                                    .font(.callout).foregroundStyle(.secondary)
                                TextField("Absolute remote helper path", text: $remote.bridge)
                                    .textFieldStyle(.roundedBorder)
                                Menu("Choose host helper") {
                                    Button("Windows · Studio bridge") { remote.bridge = RemoteEndpoint.windowsIMU }
                                    Button("Windows · Microsoft Store") { remote.bridge = RemoteEndpoint.windowsStore }
                                    Button("Windows · Standalone") { remote.bridge = "C:/Program Files/Time Card/Remote Bridge/TimeCardRemoteBridge.exe" }
                                    Button("macOS") { remote.bridge = RemoteEndpoint.defaultBridge }
                                    Button("Linux") { remote.bridge = "/usr/local/bin/timecard-remote-bridge" }
                                }.disabled(remote.connected)
                                if remote.isWindowsHost {
                                    Toggle("Reconnect to this card at launch", isOn: $remote.reconnectAtLaunch)
                                        .disabled(remote.host.isEmpty)
                                }
                                Text(remote.isWindowsHost ? "Windows connections open in read-only mode. Studio uses the existing SSH key and remembers the selected card for automatic reconnection." : "Your host determines which workspaces are available. Hardware changes require confirmation.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.disabled(remote.connected || remote.busy).padding(20).frame(width: 450)
                        }
                    Spacer(minLength: 0)
                    if remote.busy { ProgressView().controlSize(.small) }
                } else {
                    Text("Hardware connected to this Mac").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            if remote.selected {
                HStack {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Label(remote.status, systemImage: remote.isFresh() && remote.cardReady ? "checkmark.shield" : "network")
                            .foregroundStyle(remote.isFresh() && remote.cardReady ? Color.green : .secondary)
                    }.font(.caption)
                    Spacer()
                    if remote.cards.count > 1 || (!remote.cards.isEmpty && !remote.cardReady) {
                        Picker("Remote card", selection: Binding(get: { remote.selectedService ?? "" }, set: { service in
                            Task { await remote.selectService(service) }
                        })) {
                            Text("Select card").tag("")
                            if let previous = remote.selectedService, !remote.cards.contains(where: { $0["id"].string == previous }) {
                                Text("Unavailable service " + previous).tag(previous)
                            }
                            ForEach(remote.cards, id: \.self) { card in
                                Text(card["name"].display + " · " + card["id"].display).tag(card["id"].string ?? "")
                            }
                        }.frame(maxWidth: 400).disabled(!remote.connected || remote.busy || remote.editing || remote.sessionActive)
                    }
                    Text("Local hardware monitoring paused").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(12).background(.regularMaterial)
    }
}

struct RemoteControlCenterView: View {
    @EnvironmentObject private var remote: RemoteCardMonitor
    let page: ControlCenterPage
    @State private var showCalibration = false
    @State private var action: RemoteAction?
    @State private var importedProfile: RemoteJSON?
    @State private var fileMessage = ""
    private var s: RemoteJSON { remote.snapshot }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if page == .timeFlow {
                    RemoteTimeFlowView()
                    if !remote.errorMessage.isEmpty { Text(remote.errorMessage).font(.callout).foregroundStyle(.orange) }
                } else if page == .dynamics {
                    ClockDynamicsView()
                    if !remote.errorMessage.isEmpty { Text(remote.errorMessage).font(.callout).foregroundStyle(.orange) }
                } else {
                header
                RemoteSessionBanner()
                if (page == .gnss || page == .timeSync) && remote.isWindowsHost && RemoteConnectionPreferences.available {
                    HStack {
                        Label("GNSS clock calibration", systemImage: "waveform.path.ecg").font(.headline)
                        Spacer()
                        Button("Compare clocks…") { remote.pauseSky(); showCalibration = true }
                            .disabled(remote.sessionActive || remote.busy || remote.editing || !remote.allowControl || remote.host.isEmpty)
                    }
                    .sheet(isPresented: $showCalibration) {
                        CalibrationView(endpoint: .init(host: remote.host, bridge: remote.bridge))
                    }
                }
                if !remote.errorMessage.isEmpty {
                    Label(remote.errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }
                if !remote.cardReady && s["connected"].bool != true { connectionHelp }
                else { workspace }
                if !fileMessage.isEmpty { Text(fileMessage).font(.caption).textSelection(.enabled) }
                }
            }.padding(22)
        }
        .sheet(item: $action) { selected in
            RemoteOperationSheet(action: selected, profile: importedProfile)
                .environmentObject(remote)
        }
        .onDisappear { remote.setWorkspace(nil); remote.setSection(nil) }
        .task(id: page) {
            let workspace: RemoteMonitorWorkspace? = switch page {
            case .gnss: .gnss; case .atomic: .atomic; case .sensors: .motion; case .i2c: .leds; default: nil
            }
            remote.setSection(sectionKey)
            remote.setWorkspace(workspace)
            await remote.tick()
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("REMOTE TIME CARD", systemImage: "network").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                Spacer()
                if remote.canReviewWindows {
                    Button { Task { await remote.changeWindowsMode() } } label: {
                        Label(remote.controlsEnabled ? "Return to read-only" : "Enable reviewed controls",
                              systemImage: remote.controlsEnabled ? "lock" : "lock.open")
                    }
                    .disabled(remote.busy || remote.editing)
                    .help("Reconnect to this card for this session. Changes require Prepare Review and APPLY.")
                }
                Text(remote.connected ? (remote.isWindowsHost ? (remote.controlsEnabled ? "WINDOWS · REVIEW REQUIRED" : "WINDOWS · READ ONLY") : "REMOTE CONNECTION") : "DISCONNECTED")
                    .font(.caption2.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.quaternary, in: Capsule())
            }
            Text(remote.endpoint?.host ?? remote.host).font(.system(.title, design: .rounded).weight(.semibold))
            if !remote.sessionActive { Text(remote.message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            if remote.cardReady && !remote.supportsSessions && s["platform"].string == nil {
                Label("Remote helper update required: install helper build 2 and development app build 85 or newer on the hardware Mac to enable live GNSS, SA53, IMU and serial sessions.", systemImage: "arrow.down.circle")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            if let updated = remote.lastUpdated, !remote.sessionActive {
                if remote.cardReady && !remote.supportsMonitoring && s["platform"].string == nil {
                    Text("Update the remote terminal helper to build 4 for automatic monitoring and one-click reads. Configuration controls still require confirmation.")
                        .font(.callout).foregroundStyle(.orange)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let age = max(0, ProcessInfo.processInfo.systemUptime - (remote.lastUptime ?? 0))
                    Text("Service \(remote.selectedService ?? "unselected") · Received \(updated.formatted(date: .omitted, time: .standard)) · \(Int(age)) s ago" +
                         (remote.isFresh() ? "" : " · STALE / PAUSED"))
                        .font(.caption.monospaced()).foregroundStyle(remote.isFresh() ? Color.secondary : .orange)
                }
            }
            ForEach(s["errors"].items, id: \.self) { Text($0.display).font(.caption).foregroundStyle(.orange) }
        }
    }
    private var connectionHelp: some View {
        ControlCenterPanel(title: "Connect to a remote Time Card", subtitle: "A secure SSH session, with hardware access confined to the hardware host") {
            Text("Enter the SSH host and select Connect. If the host has more than one card, choose one in the Remote card menu.")
            DisclosureGroup("Advanced connection setup") {
                Text("The encrypted transport uses your existing SSH keys. Choose the helper for the Windows, macOS or Linux hardware host. Available workspaces and controls depend on that host's advertised capabilities.").font(.callout).foregroundStyle(.secondary)
                Text("ssh -o BatchMode=yes " + remote.host + " whoami").font(.callout.monospaced()).textSelection(.enabled)
            }
            Text(remote.isWindowsHost ? "Windows requires the Time Card driver and the remote bridge for your Windows account. For a Store installation, choose Windows · Microsoft Store in connection settings." : "Choose the host helper in connection settings. Use an SSH key that you have tested in Terminal.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private var sectionKey: String? {
        switch page {
        case .atomic: "atomic"
        case .i2c: "leds"
        case .timing: "timing"
        case .gnss: "gnss"
        case .uart: "uart"
        case .clock, .timeSync: "clock"
        case .fpga: "fpga"
        case .hardware, .driver, .subsystems: "inventory"
        case .flash: "flash"
        case .operations: "profile"
        default: nil
        }
    }
    @ViewBuilder private var workspace: some View {
        if remote.hasWorkspaces && (sectionKey != nil || page == .observatory) {
            windowsPage
        } else { standardPage }
    }
    @ViewBuilder private var standardPage: some View {
        switch page {
        case .overview: overview
        case .clock, .timeSync: clock
        case .sma: sma
        case .timing: timing
        case .gnss: gnss
        case .atomic:
            if (remote.isWindowsHost && isART) || (!remote.isWindowsHost && s["board_profile"].int == 3) {
                ClockLoopDiagram(art: true, status: "Reference diagram · This host does not expose bridge telemetry")
            } else { atomic }
        case .sensors:
            if remote.isWindowsHost { WindowsIMUPanel() } else { sensors }
        case .i2c: leds
        case .uart: serial
        case .operations: profiles
        case .telemetry: telemetry
        case .hardware, .subsystems, .driver: hardware
        default:
            ControlCenterPanel(title: "Not exposed by the remote bridge", subtitle: page.rawValue) {
                Text("This workspace is available in local mode only. Advanced FPGA engines, firmware maintenance, clock steering and Precision Observatory acquisition are not forwarded over SSH in this release.")
                Text("No local hardware controls are shown while a remote target is selected.").foregroundStyle(.secondary)
            }
        }
    }
    private var overview: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                metric("RAW PHC", phc, "Epoch unqualified", "clock", .cyan)
                metric("CLOCK CORE", syncText, "Last received FPGA status", "waveform.path", !remote.isFresh() ? .gray : s["clock_sync"].bool == true ? .green : .orange)
                metric("CONNECTION ROUND TRIP", remote.roundTripMS.map { String(format: "%.1f ms", $0) } ?? "Unavailable", "Not clock offset or timing accuracy", "network", .blue)
            }
            HStack(alignment: .top, spacing: 18) { identity; clockStatus }
            sma
        }
    }
    private var phc: String {
        guard let seconds = s["phc_seconds"].string, let ns = s["phc_nanoseconds"].int else { return "Unavailable" }
        return seconds + String(format: ".%09d", ns)
    }
    private var syncText: String { s["clock_sync"].bool.map { $0 ? "In sync" : "Not synchronized" } ?? "Unavailable" }
    private var identity: some View {
        ControlCenterPanel(title: "Remote hardware", subtitle: "Reported by the selected driver service") {
            row("Board", s["board"]); if remote.isWindowsHost { row("Serial",s["serial"]) }; row("PCI", s["pci"]); row("Register map", s["layout"])
            row("Driver", s["driver"]); row("ABI", s["abi"])
        }
    }
    @ViewBuilder private var advaTiming: some View {
        let board = s["adva"]
        if !board.fields.isEmpty {
            ControlCenterPanel(title: "ADVA timing", subtitle: "Latest host sample  /  Raw clock epochs are unqualified") {
                row("PCI ID", board["pci_id"])
                if board["phc"].string != nil { row("PHC", board["phc"]) }
                row("PCIe PTM", board["ptm"]["state"])
                if board["ptm"]["errno"].int != nil { row("Host errno", board["ptm"]["errno"]) }
                if board["ptm"]["phc_ns"].string != nil {
                    row("Precise PHC (ns)", board["ptm"]["phc_ns"])
                    row("Host realtime (ns)", board["ptm"]["realtime_ns"])
                    row("Raw difference (ns)", board["ptm"]["phc_minus_realtime_ns"])
                }
                row("PPS", board["pps"]["state"])
                if board["pps"]["device"].string != nil { row("PPS device", board["pps"]["device"]) }
                if board["pps"]["sequence"].int != nil {
                    row("Last assert", board["pps"]["timestamp"])
                    row("Sequence", board["pps"]["sequence"])
                }
                if board["vectors"].int != nil {
                    row("PCI vectors", board["vectors"])
                    row("CPLD", board["cpld"])
                    row("Ethernet", board["ethernet"])
                    ForEach(Array(board["interfaces"].items.enumerated()), id: \.offset) { _, nic in
                        row(nic["name"].display, nic["state"])
                        row("RX errors", nic["rx_errors"])
                        row("TX errors", nic["tx_errors"])
                    }
                }
            }
        }
    }
    private var clockStatus: some View {
        ControlCenterPanel(title: "Clock status", subtitle: "A synchronized core does not qualify the PHC epoch") {
            row("Selected source", s["clock"]["name"]); row("Active source", s["clock"]["active"])
            row("UTC offset (seconds)", s["utc_offset"]); row("Offset valid", s["utc_offset_valid"])
            row("Leap information valid", s["leap_valid"])
        }
    }
    private var clock: some View {
        VStack(alignment: .leading, spacing: 18) {
            metric("REMOTE RAW PHC", phc, s["time_qualification"].display, "clock.badge.exclamationmark", .cyan)
            clockStatus
            advaTiming
            ControlCenterPanel(title: "Available clock sources", subtitle: "Live advertised source IDs") {
                ForEach(s["clock"]["sources"].items, id: \.self) { source in row(source["id"].display, source["name"]) }
                if s["adva"].fields.isEmpty && (!remote.isWindowsHost || !s["clock"]["sources"].items.isEmpty) {
                    actionButton(.source, supported: remote.supports("Clock source"))
                } else { Text("Clock source selection is fixed for this profile.").foregroundStyle(.secondary) }
            }
            Text("SSH latency cannot establish a precise offset to this Mac. Neither the laptop nor the remote system clock is steered by remote mode. UTC/TAI labels remain unqualified.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private var sma: some View {
        ControlCenterPanel(title: "SMA routing", subtitle: "Blue inputs · Amber outputs · Fixed routes cannot be changed") {
            if s["sma"].items.isEmpty { Text("SMA telemetry unavailable.").foregroundStyle(.secondary) }
            ForEach(s["sma"].items, id: \.self) { route in
                HStack(spacing: 12) {
                    let input = route["direction"].string == "input"
                    Image(systemName: input ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill")
                        .foregroundStyle(route["disabled"].bool == true ? .gray : input ? .blue : Color(red: 1, green: 2.0 / 3, blue: 0))
                    Text("SMA " + route["connector"].display).font(.headline)
                    Text(route["direction"].display.capitalized).foregroundStyle(.secondary)
                    Spacer()
                    Text(route["function_name"].display + " (" + route["function"].display + ")").monospacedDigit()
                    if route["fixed_direction"].bool == true || route["fixed_function"].bool == true {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Fixed direction or function")
                    }
                }.padding(.vertical, 7)
            }
            if remote.hasWorkspaces {
                DisclosureGroup("Route register values") {
                    ForEach(s["sma"].items, id: \.self) { route in
                        row("SMA " + route["connector"].display, .string("Input " + hex(route["inputs"]) + "   Output " + hex(route["outputs"])))
                    }
                }
            }
            actionButton(.sma, supported: remote.supports("SMA") && s["sma"].items.contains {
                $0["present"].bool == true && ($0["fixed_direction"].bool == false || $0["fixed_function"].bool == false)
            })
            resultPanel("sma")
        }
    }
    private var timing: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(["pps1", "pps2"], id: \.self) { key in
                ControlCenterPanel(title: key == "pps1" ? "PPS output engine" : "PPS input engine", subtitle: "Raw driver state; writable masks are enforced by the bridge") {
                    jsonRows(s[key])
                }
            }
            actionButton(.pps, supported: remote.supports("PPS engines"))
            ControlCenterPanel(title: "Frequency counters", subtitle: "Measurements are withheld when invalid") {
                if s["frequency"].items.isEmpty { Text("Frequency counter capability is not advertised by this card.").foregroundStyle(.secondary) }
                ForEach(s["frequency"].items, id: \.self) { counter in jsonRows(counter); Divider() }
                actionButton(.frequency, supported: remote.supports("Frequency"))
            }
            resultPanel("timing")
        }
    }
    private var gnss: some View {
        VStack(alignment: .leading, spacing: 18) {
            RemoteSessionWorkspace(kind: .gnss, send: {})
            ControlCenterPanel(title: "GNSS receiver", subtitle: "Live receiver telemetry comes directly from the card UART") {
                HStack {
                    actionButton(.liveGNSS, supported: remote.supports("UART") && remote.supportsSessions)
                    actionButton(.gnss, supported: remote.supports("UART"))
                }
                Text("Live GNSS starts when this page opens, using UART 0 at 115200 baud. The sky map, navigation, survey-in and RF status refresh continuously. Use the controls below to choose a different port or take a snapshot. Persistent receiver settings are not changed.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Optional FPGA summary registers") {
                    row("FPGA GNSS telemetry available", s["gnss_telemetry"])
                    row("Fix", s["gnss_fix"]); row("Satellites seen", s["satellites_seen"]); row("Satellites locked", s["satellites_locked"])
                    Text("Unavailable FPGA registers do not mean the UART receiver is unavailable.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let record = remote.records["gnss"] {
                ControlCenterPanel(title: "Satellite sky map", subtitle: "Snapshot only, from a complete checksum-valid NAV-SAT frame") {
                    recordAge(record)
                    ReceiverSatelliteSkyMapView(signals: satelliteSignals(record.value))
                        .frame(minHeight: 320)
                    if satelliteSignals(record.value).isEmpty { Text("This capture contains no valid NAV-SAT geometry. Poll NAV-SAT to populate the map.").foregroundStyle(.secondary) }
                }
                resultPanel("gnss")
            }
        }
    }
    private func satelliteSignals(_ record: RemoteJSON) -> [ReceiverSatelliteSignal] {
        record["satellites"].items.compactMap { value in
            guard let id = value["id"].string, let constellation = value["constellation"].string else { return nil }
            let elevation = value["elevation"].int.flatMap { (-90...90).contains($0) ? $0 : nil }
            let azimuth = value["azimuth"].int.flatMap { (0..<360).contains($0) ? $0 : nil }
            return .init(source: "Remote NAV-SAT snapshot", constellation: constellation, satelliteID: id,
                         cn0: value["cn0"].int, elevation: elevation, azimuth: azimuth,
                         usedInFix: value["used"].bool, quality: "Remote snapshot", flags: nil)
        }
    }
    private var atomic: some View {
        VStack(alignment: .leading, spacing: 18) {
            RemoteSessionWorkspace(kind: .atomic, send: {})
            if remote.hardwareSession?.kind != .atomic {
                if let record = remote.records["atomic"] {
                    let values = record.value["atomic"]["values"].fields.compactMapValues(\.string)
                    let sample = SA53Snapshot(capturedAt: record.received, serviceID: 0, values: values, warnings: [])
                    ClockLoopDiagram.sa53(sample, historical: !remote.connected || !sample.isFresh(at: .now))
                } else { ClockLoopDiagram.sa53(nil) }
            }
            ControlCenterPanel(title: "SA53 atomic clock", subtitle: "Live telemetry and reviewed parameter controls") {
                Text("Updated same-user clients pause peripheral I/O while a live session owns the card. Close older clients first. Stop acquisition before parameter changes. ART mRO-50 is not exposed by this bridge.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack { actionButton(.atomicRefresh, supported: remote.supports("UART")); actionButton(.atomicSet, supported: remote.records["atomic"] != nil); actionButton(.atomicAck, supported: remote.records["atomic"] != nil) }
                actionButton(.liveAtomic, supported: remote.supports("UART") && remote.supportsSessions)
                if let record = remote.records["atomic"], remote.hardwareSession?.kind != .atomic {
                    recordAge(record)
                    row("Alarms", record.value["alarms"]); row("Qualified phase (ns)", record.value["phase_ns"])
                    jsonRows(record.value["atomic"]["values"])
                    ForEach(record.value["atomic"]["warnings"].items, id: \.self) { Text($0.display).foregroundStyle(.orange) }
                    DisclosureGroup("Supported parameter ranges") { jsonRows(record.value["parameters"]) }
                } else if remote.records["atomic"] == nil { Text("SA53 status loads automatically. Configuration buttons become available after identity and telemetry arrive.").foregroundStyle(.secondary) }
            }
        }
    }
    private var sensors: some View {
        VStack(alignment: .leading, spacing: 18) {
            RemoteSessionWorkspace(kind: .motion, send: {})
            ControlCenterPanel(title: "IMU connection", subtitle: "Live orientation and low-rate motion trends load automatically") {
                HStack { actionButton(.motion, supported: remote.supports("Fused IMU")); actionButton(.imu, supported: remote.supports("Fused IMU")) }
                actionButton(.liveMotion, supported: remote.supports("Fused IMU") && remote.supportsSessions)
                if let record = remote.records["motion"] {
                    recordAge(record)
                    let sample = record.value["motion"].decode(MotionSample.self)
                    let frame = MotionFrame(windows: false, profile: remote.snapshot["board_profile"].int, chip: sample?.sensorName)
                    MotionBoardScene(quaternion: sample?.quaternion, frame: frame, isSnapshot: true)
                        .id(remote.selectedService).frame(height: 280)
                    Text(frame.hint).font(.caption).foregroundStyle(.secondary)
                    jsonRows(record.value["motion"])
                } else { Text("Open this page to start live IMU readings. Snapshot and report controls are available for diagnostics. High-rate vibration spectra are not available from this polling path.").foregroundStyle(.secondary) }
            }
            ControlCenterPanel(title: "Board sensors", subtitle: "Explicit bounded I2C transactions") {
                actionButton(.sensors, supported: remote.supports("Sensors"))
                resultPanel("sensors")
            }
        }
    }
    private var leds: some View {
        ControlCenterPanel(title: "LEDs", subtitle: "No automatic startup or color changes are performed by remote mode") {
            HStack { actionButton(.leds, supported: remote.supports("LEDs")); actionButton(.led, supported: remote.supports("LEDs")) }
            if let record = remote.records["leds"] {
                recordAge(record)
                ForEach(record.value["leds"].items, id: \.self) { led in
                    HStack {
                        Circle().fill(Color(red: Double(led["red"].int ?? 0) / 255, green: Double(led["green"].int ?? 0) / 255, blue: Double(led["blue"].int ?? 0) / 255)).frame(width: 16, height: 16).overlay(Circle().stroke(.secondary.opacity(0.4)))
                        Text(led["name"].display).font(.headline); Spacer()
                        Text("Present: \(led["present"].display) · Enabled: \(led["enabled"].display) · Current: \(led["current"].display)").font(.callout)
                    }
                }
                DisclosureGroup("Complete LED readback") { jsonRows(record.value["leds"]) }
            } else { Text("Read LED states to populate this panel. A remote GUI's automatic LED policy may overwrite manual changes.").foregroundStyle(.secondary) }
            Text("Arbitrary I2C transfers and EEPROM writes are not exposed remotely.").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var serial: some View {
        VStack(alignment: .leading, spacing: 18) {
        RemoteSessionWorkspace(kind: .serial, send: { openAction(.serialSend) })
        ControlCenterPanel(title: "Remote UART", subtitle: "Persistent serial console or bounded 1 to 5 second capture") {
            actionButton(.liveSerial, supported: remote.supports("UART") && remote.supportsSessions)
            actionButton(.serial, supported: remote.supports("UART"))
            Text("Capture uses the card's native UART channels. Other serial clients must be stopped first. Local /dev device paths are never used to access the remote card.").font(.callout).foregroundStyle(.secondary)
            resultPanel("serial")
        }
        }
    }
    private var profiles: some View {
        ControlCenterPanel(title: "Remote configuration profiles", subtitle: "Native JSON profiles, reviewed against the selected remote card") {
            HStack {
                Button("Capture profile") { Task { await remote.captureProfile() } }.disabled(!remote.cardReady || !remote.supportsProfiles || remote.busy || remote.editing || remote.sessionActive)
                Button("Import and review…") { importProfile() }.disabled(!remote.canEdit(.profileApply))
                if let value = remote.records["profiles"]?.value["profile"], value != .null {
                    Button("Export profile…") { export(value, name: "TimeCard-remote-profile.json") }
                }
            }
            Text("Capture needs no confirmation. Apply requires a matching target, baseline validation, an unexpired review and verified readback. Existing export files are never overwritten. XML migration, self-test and firmware operations remain local-only.")
                .font(.callout).foregroundStyle(.secondary)
            resultPanel("profiles")
        }
    }
    private var telemetry: some View {
        VStack(alignment: .leading, spacing: 18) {
            ControlCenterPanel(title: "SSH response latency", subtitle: "Up to 180 core snapshots in this session; not PHC accuracy") {
                Chart(remote.history) { point in
                    PointMark(x: .value("Received", point.date), y: .value("Round trip (ms)", point.roundTripMS)).foregroundStyle(.blue)
                }.frame(height: 200).chartYAxisLabel("ms")
            }
            ControlCenterPanel(title: "Remote cross-timestamp sampling window", subtitle: "Measured on the hardware host, independent of the SSH round trip") {
                Chart(remote.history) { point in
                    if let ns = point.sampleWindowNS {
                        PointMark(x: .value("Received", point.date), y: .value("Window (ns)", ns)).foregroundStyle(.cyan)
                    }
                }.frame(height: 180).chartYAxisLabel("ns")
            }
            ControlCenterPanel(title: "Session log", subtitle: "Connection and operation diagnostics") {
                ForEach(Array(remote.log.enumerated()), id: \.offset) { _, line in Text(line).font(.caption.monospaced()).textSelection(.enabled) }
            }
        }
    }
    private var hardware: some View {
        VStack(alignment: .leading, spacing: 18) {
            identity
            advaTiming
            ControlCenterPanel(title: "Remote bridge capabilities", subtitle: "Only advertised and implemented operations are enabled") {
                Text(s["capabilities"].items.map(\.display).joined(separator: " · ")).textSelection(.enabled)
                row("Clock core version", s["clock_version"]); row("ToD version", s["tod_version"])
                row("Remote helper build", s["bridge_build"])
                Text("Driver installation, activation and approval must be performed on the hardware host. This page cannot activate the laptop's driver while remote mode is selected.").foregroundStyle(.secondary)
                Button("Export core snapshot…") { export(s, name: "TimeCard-remote-snapshot.json") }
                DisclosureGroup("Complete core snapshot") { jsonRows(s) }
            }
        }
    }
    private func actionButton(_ action: RemoteAction, supported: Bool) -> some View {
        Button(action.title + "…") { openAction(action) }.disabled(!supported || !remote.canEdit(action))
            .help(remote.canReviewWindows && !remote.controlsEnabled ? "Choose Enable reviewed controls at the top of this page first." : !supported ? "Not advertised or available on this card" : action.isRoutineMonitoring ? "Read or start monitoring, no APPLY confirmation required" : "Review this hardware change before confirming")
    }
    private func openAction(_ action: RemoteAction) {
        Task {
            if remote.ownsAutomaticSession { await remote.pauseMonitoringForEditor() }
            guard !remote.sessionActive || action == .serialSend else { return }
            if action.isRoutineMonitoring && action.fields.isEmpty {
                await remote.performMonitoring(action, args: [])
            } else if remote.beginEditor(for: action) { importedProfile = nil; self.action = action }
        }
    }
    private func metric(_ title: String, _ value: String, _ detail: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text(value).font(.system(.title3, design: .monospaced).weight(.semibold)).textSelection(.enabled).minimumScaleFactor(0.7).lineLimit(2)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, minHeight: 94, alignment: .leading).padding(18)
            .background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
    }
    private func row(_ label: String, _ value: RemoteJSON) -> some View {
        HStack(alignment: .top) { Text(label).foregroundStyle(.secondary); Spacer(); Text(value.display).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(.callout)
    }
    @ViewBuilder private func jsonRows(_ value: RemoteJSON) -> some View {
        if !value.fields.isEmpty {
            ForEach(value.fields.keys.sorted(), id: \.self) { key in row(key, value[key]) }
        } else if !value.items.isEmpty {
            ForEach(Array(value.items.enumerated()), id: \.offset) { index, item in row(String(index + 1), item) }
        } else { Text(value.display).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
    }
    private func recordAge(_ record: RemoteRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text("SNAPSHOT · Received \(record.received.formatted(date: .omitted, time: .standard)) · \(Int(max(0, ProcessInfo.processInfo.systemUptime - record.uptime))) s ago · Not continuously refreshed")
                .font(.caption.monospaced()).foregroundStyle(.orange)
        }
    }
    @ViewBuilder private func resultPanel(_ key: String) -> some View {
        if let record = remote.records[key] {
            recordAge(record)
            if remote.hasWorkspaces { jsonRows(record.value["readback"]) }
            else { DisclosureGroup("Operation result and readback") { jsonRows(record.value) } }
            Button("Export result…") { export(record.value, name: "TimeCard-remote-\(key).json") }
        }
    }
    private func importProfile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let value = try RemoteFiles.readProfile(url)
            if remote.beginEditor() { importedProfile = value; action = .profileApply }
        } catch { remote.reportFileError(error) }
    }
    private func export(_ value: RemoteJSON, name: String) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try RemoteFiles.export(value, to: url); fileMessage = "Saved " + url.path }
        catch { remote.reportFileError(error) }
    }
}

private struct RemoteOperationSheet: View {
    @EnvironmentObject private var remote: RemoteCardMonitor
    @Environment(\.dismiss) private var dismiss
    let action: RemoteAction
    let profile: RemoteJSON?
    @State private var values = Array(repeating: "", count: 8)
    @State private var typed = ""
    private func fieldTitle(_ index: Int, _ fallback: String) -> String {
        if remote.isWindowsHost && action == .led {
            if index == 4 { return "Global current (1 to 128)" }
            if index == 0 && remote.snapshot["board_profile"].int == 4 { return "LED (0 for GNSS 1, 2 to 5 for SMA 1 to 4)" }
        }
        return fallback
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(action.title, systemImage: "checkmark.shield").font(.title2.bold())
            Text("Target: \(remote.endpoint?.host ?? "Disconnected") · Service \(remote.selectedService ?? "unselected")")
                .font(.callout.monospaced()).textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(remote.isWindowsHost && action == .pps ? "Use 1 to 999 ms for output width and 0 for input. Cable delay is signed in ns." : action.isRoutineMonitoring ? "Routine monitoring uses the selected UART or sensor bus and may select baud or start volatile IMU reports. It does not write persistent receiver or clock settings." : action.warning)
                        .font(.callout).foregroundStyle(action.isRoutineMonitoring ? Color.secondary : .orange)
                    if let review = remote.review {
                        Text(review.summary).font(.headline)
                        Text(review.detail.isEmpty ? "No configuration differences were found." : review.detail)
                            .font(.callout.monospaced()).textSelection(.enabled)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let remaining = Int(max(0, review.deadline - ProcessInfo.processInfo.systemUptime))
                            Text(remaining > 0 ? "Review expires in \(remaining) seconds." : "Review expired. Cancel and prepare a new review.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        TextField("Type APPLY to confirm this remote operation", text: $typed).textFieldStyle(.roundedBorder)
                    } else {
                        ForEach(Array(action.fields.enumerated()), id: \.offset) { index, field in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(fieldTitle(index, field.label)).font(.callout)
                                TextField("Example: " + field.example, text: $values[index]).textFieldStyle(.roundedBorder)
                            }
                        }
                        if action == .profileApply { Text("The imported native profile will be validated on the hardware host before a change plan is shown.").foregroundStyle(.secondary) }
                        if !action.isRoutineMonitoring {
                            Text("Prepare reads the remote baseline and presents the exact operation. No requested changes are applied until you type APPLY and confirm.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !remote.errorMessage.isEmpty { Text(remote.errorMessage).foregroundStyle(.orange).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel") { Task { await remote.cancelEditor(); if !remote.editing { dismiss() } } }.disabled(remote.busy).keyboardShortcut(.cancelAction)
                Spacer()
                if remote.busy { ProgressView().controlSize(.small); Text("Waiting for remote bridge…").font(.caption) }
                if action.isRoutineMonitoring {
                    Button(action.startsSession ? "Start" : "Read") {
                        Task {
                            await remote.performMonitoring(action, args: Array(values.prefix(action.fields.count)))
                            if remote.errorMessage.isEmpty { dismiss() }
                        }
                    }.disabled(remote.busy || !remote.connected)
                } else if remote.review != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Button("Apply to Remote Card") { Task { await remote.apply(typed); if !remote.editing { dismiss() } } }
                            .disabled(!remote.canApply(typed)).buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Prepare Review") { Task { await remote.prepare(action, args: Array(values.prefix(action.fields.count)), profile: profile) } }
                        .disabled(remote.busy || !remote.controlsEnabled).buttonStyle(.borderedProminent)
                }
            }
        }.padding(24).frame(width: 660, height: 570).interactiveDismissDisabled(true)
            .onAppear { if action.isRoutineMonitoring { for (index, field) in action.fields.enumerated() { values[index] = field.example } } }
    }
}

private struct WindowsIMUPanel: View {
    @EnvironmentObject private var remote: RemoteCardMonitor

    var body: some View {
        let board = remote.snapshot["board"].string ?? "Time Card"
        ControlCenterPanel(title: "Sensors and IMU", subtitle: board + "  ·  Readings in sensor coordinates") {
            if !remote.hasIMUProtocol {
                ContentUnavailableView("IMU bridge required", systemImage: "cable.connector",
                    description: Text("This bridge sends clock data only. Disconnect, open connection settings and select the installed Windows Studio bridge."))
            } else if !remote.canReadIMU {
                ContentUnavailableView("No supported IMU on this card", systemImage: "sensor",
                    description: Text("Select an IMU-equipped card in the Remote card menu."))
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    panel(at: ProcessInfo.processInfo.systemUptime)
                }
            }
        }
    }

    private func panel(at now: Double) -> some View {
        let points = remote.imuPoints
        let last = points.last
        let fresh = last?.fresh(at: now) == true && remote.isFresh(at: now)
        let sample = fresh ? last?.sample : nil
        let frame = MotionFrame(windows: true, profile: remote.snapshot["board_profile"].int, chip: last?.sample.chip)
        let rotation = sample.map { s in
            MotionQuaternion(x: s.quaternion[0], y: s.quaternion[1], z: s.quaternion[2], w: s.quaternion[3])
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                if remote.imuPaused {
                    Label(remote.imuError.isEmpty ? "Paused" : "Reading stopped", systemImage: "pause.circle").foregroundStyle(.orange)
                } else if let sample {
                    Label(sample.chip + "  ·  LIVE", systemImage: "waveform.path.ecg")
                        .font(.headline).foregroundStyle(.green)
                    if points.count >= 2, let first = points.first, let last, last.id > first.id {
                        Text(String(format: "%.1f reads/s", Double(points.count - 1) / (last.id - first.id)))
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } else if last != nil {
                    Label("Waiting for fresh data", systemImage: "clock").foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Waiting for a valid orientation report")
                }
                Spacer()
                Button(remote.imuPaused ? "Resume" : "Pause") { remote.pauseIMU(!remote.imuPaused) }
            }
            if !remote.imuError.isEmpty { Text(remote.imuError).foregroundStyle(.orange) }
            HStack(spacing: 20) {
                MotionBoardScene(quaternion: rotation, frame: frame).id(remote.selectedService).frame(minWidth: 250, maxWidth: .infinity, minHeight: 235, idealHeight: 250)
                VStack(alignment: .leading, spacing: 14) {
                    angle("Heading", sample?.heading, .blue)
                    angle("Roll", sample?.roll, .teal)
                    angle("Pitch", sample?.pitch, .orange)
                    if let sample {
                        Text("Calibration  \(sample.calibration) / 3").font(.caption.monospacedDigit())
                        if let t = sample.temperature { Text(String(format: "%.1f °C", t)) }
                    }
                }.frame(width: 150, alignment: .leading)
            }
            Text(frame.hint).font(.caption).foregroundStyle(.secondary)
            if let sample {
                Divider()
                Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 7) {
                    GridRow {
                        Text("Measurement").gridColumnAlignment(.leading)
                        Text("X").foregroundStyle(.red)
                        Text("Y").foregroundStyle(.green)
                        Text("Z").foregroundStyle(.blue)
                        Text("Unit")
                    }.font(.caption.bold())
                    vector("Acceleration", sample.acceleration, "m/s²")
                    vector("Linear acceleration", sample.linear, "m/s²")
                    vector("Gravity", sample.gravity, "m/s²")
                    vector("Angular velocity", sample.gyro, "°/s")
                    vector("Magnetic field", sample.magnetic, "µT")
                }.font(.callout.monospacedDigit())
            }
            if let first = points.first, points.count > 1 {
                Text("Linear acceleration magnitude").font(.headline)
                Chart(points) { point in
                    PointMark(x: .value("Seconds", point.id - first.id), y: .value("m/s²", point.sample.magnitude))
                        .foregroundStyle(fresh ? Color.teal : .secondary).symbolSize(14)
                }
                .frame(height: 110).chartYAxisLabel("m/s²")
                Text("Up to 60 seconds of received samples. The time axis uses receipt times on this Mac.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func angle(_ label: String, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value.map { String(format: "%.2f°", $0) } ?? "Unavailable")
                .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
        }
    }
    private func vector(_ label: String, _ xyz: [Double], _ unit: String) -> some View {
        GridRow {
            Text(label)
            ForEach(0..<3, id: \.self) { i in Text(String(format: "%+.3f", xyz[i])) }
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

private extension RemoteControlCenterView {
    var w: RemoteJSON { remote.section }
    var isART: Bool { s["board_profile"].int == 2 }
    func hex(_ v: RemoteJSON) -> String {
        guard let value = v.int else { return "Unavailable" }
        return String(format: "0x%08llX", Int64(value))
    }
    func number(_ v: RemoteJSON, _ suffix: String) -> String {
        guard let x = v.double, x.isFinite else { return "Unavailable" }
        return x.formatted(.number.precision(.fractionLength(0...4))) + suffix
    }
    func flag(_ v: RemoteJSON) -> String { v.bool.map { $0 ? "Enabled" : "Disabled" } ?? "Unavailable" }
    func field(_ key: String) -> String {
        key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    }
    @ViewBuilder func fields(_ v: RemoteJSON, _ keys: [String]) -> some View {
        ForEach(keys, id: \.self) { key in
            if v[key] != .null { row(field(key), v[key]) }
        }
    }
    @ViewBuilder func registers(_ key: String) -> some View {
        if !w[key].fields.isEmpty && w[key]["IsPresent"].bool != false {
            DisclosureGroup(key + (w[key]["IsEnabled"].bool.map { $0 ? " · Enabled" : " · Disabled" } ?? "")) {
                fields(w[key], w[key].fields.keys.sorted())
            }
        }
    }
    @ViewBuilder var windowsPage: some View {
        if page == .observatory { observatory }
        else if w["workspace"].string != sectionKey || !remote.cardReady {
            if remote.cardReady && remote.errorMessage.isEmpty { ProgressView("Reading " + page.rawValue + "…") }
            else { Button("Retry workspace") { Task { await remote.readSection() } }.disabled(!remote.cardReady || remote.busy) }
        } else {
            HStack {
                if let date = remote.sectionReceived {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text("Updated " + date.formatted(date: .omitted, time: .standard) + (Date().timeIntervalSince(date) > 7 ? " · Stale" : ""))
                            .foregroundStyle(Date().timeIntervalSince(date) > 7 ? Color.orange : .secondary)
                    }
                }
                Spacer()
                Button("Refresh",systemImage:"arrow.clockwise") { Task { await remote.readSection() } }.disabled(remote.busy)
                Button("Export…",systemImage:"square.and.arrow.up") { export(report, name: "TimeCard-" + (sectionKey ?? "report") + ".json") }
            }.font(.callout)
            switch page {
            case .i2c: windowsLEDs
            case .timing: windowsTiming
            case .atomic: windowsAtomic
            case .uart, .gnss: windowsReceiver
            case .clock: clock; windowsClock
            case .timeSync: windowsClock; clockStatus; observatory
            case .fpga: windowsEngines
            case .subsystems: inventory
            case .hardware, .driver: hardware; inventory
            case .flash: windowsFlash
            case .operations: windowsProfile
            default: EmptyView()
            }
            if !w["unsupported"].items.isEmpty {
                Text("Unavailable in this image · " + w["unsupported"].items.map(\.display).joined(separator:", ")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(w["issues"].items, id: \.self) { Text($0.display).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        }
    }
    var report: RemoteJSON {
        .object(["core":s,"section":w,"received":.string(remote.sectionReceived?.ISO8601Format() ?? "")])
    }
    var windowsLEDs: some View {
        VStack(spacing: 16) {
            ControlCenterPanel(title: "I2C controller", subtitle: "Current bus status and channel selection") {
                HStack {
                    Label(flag(w["I2C"]["IsEnabled"]), systemImage: "cpu")
                    Spacer()
                    Text(w["I2C"]["IsBusBusy"].bool.map { $0 ? "Busy" : "Idle" } ?? "Unknown")
                    if w["Mux"]["IsPresent"].bool == true { Text("Mux " + hex(w["Mux"]["ChannelMask"])).monospaced() }
                }
                registers("I2C"); registers("Mux")
                if w["Mux"]["IsPresent"].bool == true { actionButton(.mux,supported:true) }
            }
            if remote.supports("LEDs") {
                ControlCenterPanel(title: "Board LEDs", subtitle: "Live RGB values and global current · Unfitted LEDs are omitted") {
                    ForEach(0..<6, id: \.self) { index in
                        let led = w["LED " + String(index)]
                        if led["IsPresent"].bool == true { ledRow(index, led) }
                    }
                    Text("Global current affects every LED. The Windows LED policy may restore automatic colors.").font(.caption).foregroundStyle(.secondary)
                    actionButton(.led, supported: true)
                    resultPanel("leds")
                }
            } else { Text("This board profile exposes no controllable status LEDs.").foregroundStyle(.secondary) }
            if w["Board sensors"] != .null { environment }
        }
    }
    func ledRow(_ index: Int, _ led: RemoteJSON) -> some View {
        let name = ["GNSS 1","GNSS 2","SMA 1","SMA 2","SMA 3","SMA 4"][index]
        let rgb = ["Red","Green","Blue"].map { min(255,max(0,led[$0].double ?? 0)) }
        return HStack(spacing: 14) {
            Circle().fill(Color(red:rgb[0]/255, green:rgb[1]/255, blue:rgb[2]/255))
                .overlay(Circle().stroke(.secondary.opacity(0.5))).frame(width: 20, height: 20)
            Text("\(index) · " + name).frame(width: 110, alignment: .leading)
            Text(rgb.map { String(Int($0)) }.joined(separator:"  /  ")).monospacedDigit()
            Spacer()
            Text("Current " + led["GlobalCurrent"].display)
            Text(flag(led["IsEnabled"])).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
    var environment: some View {
        let v = w["Board sensors"]
        return ControlCenterPanel(title: "Board sensors", subtitle: "Valid temperature, humidity, pressure and power readings") {
            ForEach(v["Temperatures"].items, id: \.self) { sensor in
                if sensor["IsValid"].bool == true { row(sensor["Name"].display, .string(number(sensor["TemperatureCelsius"], " °C"))) }
            }
            ForEach(["Humidity","Pressure","Environment","12 V","5 V","3.3 V"], id: \.self) { name in
                if v[name]["IsValid"].bool == true {
                    DisclosureGroup(name + " · " + sensorValue(v[name])) {
                        fields(v[name],["TemperatureCelsius","HumidityPercent","PressureHectopascals","DewPointCelsius","VoltageVolts","CurrentAmps","PowerWatts"])
                    }
                }
            }
        }
    }
    func sensorValue(_ v: RemoteJSON) -> String {
        if v["VoltageVolts"] != .null { return number(v["VoltageVolts"]," V") }
        if v["HumidityPercent"] != .null { return number(v["HumidityPercent"]," % RH") }
        if v["HasCompensatedPressure"].bool == true { return number(v["PressureHectopascals"]," hPa") }
        return number(v["TemperatureCelsius"]," °C")
    }
    var windowsTiming: some View {
        VStack(alignment: .leading,spacing: 16) {
            if remote.supports("Generators") {
                ControlCenterPanel(title: "Signal generators", subtitle: "Generator timing and SMA routing are independent. Expand a channel for pulse and start details.") {
                    ForEach(1...4, id: \.self) { i in
                        let key = "Generator " + String(i)
                        let g = w[key]
                        if g["IsPresent"].bool == true {
                            DisclosureGroup {
                                fields(g,["PeriodNanoseconds","PulseNanoseconds","PhaseNanoseconds","RepeatCount","CableDelayNanoseconds","IsActiveHigh","StartSeconds","StartNanoseconds","HasError","HasTimeJump"])
                            } label: {
                                HStack {
                                    Text(key).font(.headline)
                                    Spacer()
                                    if g["IsEnabled"].bool == true {
                                        Text(number(g["FrequencyHz"]," Hz") + " · " + number(g["DutyPercent"]," %")).monospacedDigit()
                                    }
                                    Text(g["HasError"].bool == true ? "Error" : flag(g["IsEnabled"]))
                                        .foregroundStyle(g["HasError"].bool == true ? Color.orange : .secondary)
                                }
                            }.padding(.vertical,4)
                        }
                    }
                    actionButton(.generator, supported: true)
                }
                ControlCenterPanel(title: "PPS engines", subtitle: "One pulse per second · Driver readback") {
                    ForEach(["PPS output","PPS input"], id: \.self) { name in
                        if w[name]["IsPresent"].bool == true {
                            row(name, .string(flag(w[name]["IsEnabled"]) + " · delay " + number(w[name]["CableDelayNanoseconds"]," ns")))
                            if name == "PPS output" { row("Pulse width",.string(number(w[name]["PulseWidthMilliseconds"]," ms"))) }
                            registers(name)
                        }
                    }
                    actionButton(.pps, supported: true)
                }
            } else {
                ControlCenterPanel(title:"Signal generators",subtitle:s["board"].display) {
                    Text("This card has no programmable signal generators or PPS engines. Select WiWi for these controls. Timestamp channels are under FPGA Engines.")
                    row("Clock status",.string(syncText))
                }
            }
            if !s["frequency"].items.isEmpty {
                ControlCenterPanel(title:"Frequency counters",subtitle:"Only valid measurements are shown") {
                    ForEach(s["frequency"].items,id: \.self) { v in
                        row("Counter " + v["counter"].display, .string(v["measurement_hz"].double == nil ? v["state"].display.capitalized : number(v["measurement_hz"], " Hz")))
                    }
                    actionButton(.frequency, supported:true)
                }
            }
            resultPanel("timing")
        }
    }
    private func artLoopStatus(_ m: RemoteJSON) -> String {
        guard m["IsPresent"].bool == true else { return "Reference diagram · No FPGA bridge reading" }
        let lock = m["IsLocked"].bool.map { $0 ? "Locked" : "Unlocked" } ?? "Unknown"
        let fine = m["IsFineValid"].bool == true ? m["FineAdjustment"].display : "Unavailable"
        let coarse = m["IsCoarseValid"].bool == true ? m["CoarseAdjustment"].display : "Unavailable"
        let time = remote.sectionReceived?.formatted(date: .omitted, time: .standard) ?? ""
        return "Snapshot \(time)   ·   Rb \(lock)   ·   Fine \(fine)   ·   Coarse \(coarse)"
    }
    var windowsAtomic: some View {
        let m = w["Oscillator"]
        let reading = remote.records["atomic"]
        let title = reading == nil || isART ? w["cap"]["OscillatorName"].display : "SA5x atomic clock"
        return VStack(spacing: 16) {
            if isART {
                ClockLoopDiagram(art: true, status: artLoopStatus(m))
            } else if w["cap"]["HasAtomicUart"].bool == true &&
                        (reading?.value["operation"].string != "sa53" || reading?.value["service"].string != remote.selectedService) {
                ClockLoopDiagram.sa53(nil)
            }
            ControlCenterPanel(title: title, subtitle: s["board"].display) {
                if m["IsPresent"].bool == true {
                    HStack {
                        metric("OSCILLATOR",m["IsLocked"].bool == true ? "Locked" : "Unlocked",flag(m["IsEnabled"]),"atom",.cyan)
                        metric("FINE",m["IsFineValid"].bool == true ? m["FineAdjustment"].display : "Unavailable","Adjustment code","dial.medium",.blue)
                        metric("COARSE",m["IsCoarseValid"].bool == true ? m["CoarseAdjustment"].display : "Unavailable","Adjustment code","dial.high",.indigo)
                    }
                    row("Temperature code",m["TemperatureRaw"]); row("Serial route enabled",m["IsSerialRouteEnabled"])
                    registers("Oscillator")
                } else if w["cap"]["HasAtomicUart"].bool == true && !isART {
                    if let reading, reading.value["operation"].string == "sa53",
                       reading.value["service"].string == remote.selectedService {
                        sa5xReadout(reading)
                    } else {
                        row("UART 2 present",w["UART 2"]["IsPresent"])
                        row("Recent serial activity",w["UART 2"]["HasActivity"])
                    }
                    if remote.controlsEnabled {
                        Text("Query reads one snapshot on UART 2 at 57600 baud. Pause other serial clients first.").font(.callout).foregroundStyle(.secondary)
                        actionButton(.sa53,supported:w["UART 2"]["IsPresent"].bool == true && w["Lease"]["IsActive"].bool != true)
                    } else {
                        Text("Choose Enable reviewed controls, then Query SA5x clock to read a new snapshot. Refresh checks the port only.").font(.callout).foregroundStyle(.secondary)
                    }
                } else { Text("No direct oscillator reading is available for this card.") }
                row("Discipline lease active",w["Lease"]["IsActive"])
                phase
            }
        }
    }
    @ViewBuilder var phase: some View {
        if w["Phase"]["IsPresent"].bool == true {
            row("Phase meter",.string(flag(w["Phase"]["IsEnabled"])))
            if w["Phase"]["IsPhaseValid"].bool == true { row("Phase",.string(number(w["Phase"]["PhaseNanoseconds"]," ns"))) }
        }
    }
    private var windowsSkyMap: some View {
        ControlCenterPanel(title: "GNSS satellites", subtitle: "UART 0 · UBX NAV-SAT · Existing receiver settings") {
            HStack {
                if remote.skyRunning {
                    Button("Pause sky map", systemImage: "pause.fill") { remote.pauseSky() }
                } else {
                    Button(remote.skyError.isEmpty ? "Resume sky map" : "Retry sky map", systemImage: "scope") {
                        Task { await remote.startSky() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(remote.busy || remote.editing)
                }
                if let record = remote.skyRecord {
                    let signals = satelliteSignals(record.value)
                    Text("\(signals.filter { $0.usedInFix == true }.count) used in fix")
                        .font(.callout.weight(.medium)).monospacedDigit()
                    Spacer()
                    Button("Export…") { export(record.value, name: "TimeCard-NAV-SAT.json") }
                }
            }
            if !remote.skyError.isEmpty {
                Label(remote.skyError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let record = remote.skyRecord {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let age = max(0, Int(ProcessInfo.processInfo.systemUptime - record.uptime))
                    let status = !remote.skyRunning ? "Paused" : (age > 10 ? "Stale" : "Live")
                    Text("\(status) · Last capture \(age) s ago")
                        .font(.caption).foregroundStyle(age > 10 ? Color.orange : .secondary)
                }
                ReceiverSatelliteSkyMapView(signals: satelliteSignals(record.value)).frame(minHeight: 320)
            } else if remote.skyRunning {
                ProgressView("Reading satellite positions…")
            } else if remote.skyError.isEmpty {
                Text("Sky map paused. Resume to see satellite positions and signal strength.")
            }
            Text("The map starts when you open GNSS and stops when you leave. It reads incoming messages without sending commands. Pause before using another serial reader.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var windowsReceiver: some View {
        VStack(spacing:16) {
            if page == .gnss {
                if remote.canReadSky { windowsSkyMap }
                ControlCenterPanel(title:"GNSS receiver",subtitle:"FPGA summary and serial receiver data are separate sources") {
                    if s["gnss_telemetry"].bool == true {
                        row("Fix",s["gnss_fix"]); row("Satellites seen",s["satellites_seen"]); row("Locked",s["satellites_locked"])
                    } else if remote.canReadSky {
                        Text("The FPGA has no fix summary. Satellite positions come directly from the GNSS receiver.").foregroundStyle(.secondary)
                    } else {
                        Text("For the read-only sky map, update the Windows Studio bridge to build 5 or later. Older bridges can capture a snapshot with reviewed controls.").foregroundStyle(.secondary)
                    }
                    if w["Parser"] != .null { fields(w["Parser"],["IsEnabled","Baud","HasParseError","HasChecksumError","HasUartError"]) }
                    if !remote.canReadSky {
                        actionButton(.navsat,supported:remote.supports("GNSS"))
                    }
                    if let record = remote.records["gnss"] {
                        recordAge(record)
                        ReceiverSatelliteSkyMapView(signals:satelliteSignals(record.value["readback"])).frame(minHeight:320)
                        Button("Export satellite capture…") { export(record.value,name:"TimeCard-NAV-SAT.json") }
                    }
                }
            }
            ControlCenterPanel(title:"Serial ports",subtitle:"Activity is sampled at the existing baud rate. Captures consume incoming data.") {
                ForEach(0..<4,id: \.self) { i in
                    let item = w["UART " + String(i)]
                    if item["IsPresent"].bool == true {
                        row("UART " + String(i) + " · " + ["GNSS 1","GNSS 2","Oscillator","NMEA"][i],
                            .string(item["HasActivity"].bool == true ? "Activity" : "Idle"))
                    }
                }
                if page == .uart {
                    actionButton(.receive,supported:remote.supports("UART"))
                    resultPanel("serial")
                }
            }
            if w["NMEA"] != .null {
                ControlCenterPanel(title:"NMEA output",subtitle:flag(w["NMEA"]["IsEnabled"])) {
                    fields(w["NMEA"],["Baud","HasError","IsInverted","CorrectionSeconds","LocalOffsetMinutes"])
                    registers("NMEA"); registers("Parser"); registers("UTC")
                if page == .uart { actionButton(.nmea,supported:remote.supports("NMEA")) }
                }
            }
        }
    }
    var windowsClock: some View {
        ControlCenterPanel(title:"Synchronization",subtitle:"FPGA status on the selected hardware host") {
            row("Clock core",.string(syncText))
            row("Source",s["clock"]["active"])
            if (w["Clock"]["Flags"].int ?? 0) & 16 != 0 {
                row("Reported offset",.string(number(w["Clock"]["StatusOffsetNanoseconds"]," ns")))
                row("Reported drift",.string(number(w["Clock"]["StatusDriftPpb"]," ppb")))
                registers("Clock")
            } else if w["Clock"] != .null {
                row("Sync threshold",w["Clock"]["InSyncThreshold"])
                Text("This image does not expose an offset or drift log.").foregroundStyle(.secondary)
            }
            row("Discipline lease active",w["Lease"]["IsActive"])
            phase
            if page == .clock, remote.records["timing"]?.value["operation"].string == "source" { resultPanel("timing") }
        }
    }
    var windowsEngines: some View {
        VStack(spacing:16) {
            ControlCenterPanel(title:"Timestamp channels",subtitle:"Live counters and queue depth. No queued events are consumed.") {
                ForEach(0..<6,id: \.self) { i in
                    let v = w["Timestamp " + String(i)]
                    if v["IsPresent"].bool == true {
                        DisclosureGroup {
                            fields(v,["TimestampCount","EventCount","QueueDepth","DroppedEvents","HasDropError","HasQueueOverflow","HasValidEvent","CableDelayNanoseconds"])
                        } label: {
                            HStack {
                                Text("Channel " + String(i))
                                Spacer()
                                Text(flag(v["IsEnabled"]))
                                Text("Queued " + v["QueueDepth"].display).monospacedDigit()
                            }
                        }
                    }
                }
            }
            ControlCenterPanel(title:"FPGA engines",subtitle:"Expand a block for register and status details") {
                ForEach(["FPGA","Parser","IRIG master","IRIG slave","DCF master","DCF slave"],id: \.self) { key in registers(key) }
            }
        }
    }
    var inventory: some View {
        let cores = w["Inventory"]["Cores"].items
        return ControlCenterPanel(title:"Subsystem map",subtitle:"\(cores.count) cores · Register offset and span in bytes") {
            ForEach(Array(cores.enumerated()),id: \.offset) { _, core in
                HStack {
                    Text(core["Name"].display + " · " + core["Instance"].display)
                    Spacer()
                    Text(hex(core["RegisterOffset"]) + "   + " + core["RegisterSpan"].display).font(.callout.monospaced())
                }
            }
            registers("FPGA")
            DisclosureGroup("Driver capabilities") { jsonRows(w["cap"]) }
        }
    }
    var windowsFlash: some View {
        ControlCenterPanel(title:"FPGA image", subtitle:s["board"].display) {
            if w["Image"]["IsPresent"].bool == true {
                row("Image",w["Image"]["ImageKind"]); row("Version",w["Image"]["VersionText"])
                registers("Image")
            } else {
                Text("The driver does not expose image identity on this profile.")
                row("Clock core version",.string(hex(s["clock_version"])))
            }
            registers("Flash")
            Text("Firmware writes are unavailable over SSH. Use the board vendor’s programming procedure on the host.").foregroundStyle(.secondary)
        }
    }
    var observatory: some View {
        let history = remote.history.filter { $0.rawClockDifferenceSeconds != nil }
        return ControlCenterPanel(title:"Precision Observatory",subtitle:"Raw PHC minus Windows host midpoint · Epoch unqualified · No host clock steering") {
            HStack {
                metric("PAIRED SAMPLES",String(history.count),"Up to 180 in this session","chart.dots.scatter",.blue)
                metric("LATEST DIFFERENCE",history.last?.rawClockDifferenceSeconds.map { String(format:"%.9f s",$0) } ?? "Unavailable","Includes any epoch difference","clock",.cyan)
                metric("SAMPLE WINDOW",number(s["sample_window_ns"]," ns"),"Windows host bracket","waveform",.indigo)
            }
            if history.count > 1 {
                Chart(history) { point in
                    if let value = point.rawClockDifferenceSeconds {
                        PointMark(x:.value("Received",point.date),y:.value("Raw difference",value)).foregroundStyle(.blue)
                    }
                }.chartYScale(domain:.automatic(includesZero:false)).chartYAxisLabel("s").frame(height:220)
            } else { Text("Waiting for additional cross-timestamps…") }
            Button("Export paired samples…") {
                let points: [RemoteJSON] = history.map { p in
                    .object(["received":.string(p.date.ISO8601Format()),"difference_seconds":p.rawClockDifferenceSeconds.map(RemoteJSON.number) ?? .null,
                             "window_ns":p.sampleWindowNS.map(RemoteJSON.number) ?? .null])
                }
                export(.object(["service":s["service"],"samples":.array(points)]),name:"TimeCard-cross-timestamps.json")
            }.disabled(history.isEmpty)
        }
    }
    var windowsProfile: some View {
        let cores = w["Inventory"]["Cores"].items
        let samples = remote.history.suffix(2).compactMap { $0.rawClockDifferenceSeconds }
        return ControlCenterPanel(title:"Configuration and self-test",subtitle:"Non-destructive checks · No signals are generated or routed") {
            row("Selected service",s["service"])
            row("Matched identity",.bool(w["service"] == s["service"]))
            row("FPGA cores",.integer(Int64(cores.count)))
            row("I2C present",w["I2C"]["IsPresent"])
            row("Paired clock samples",.string(samples.count == 2 ? "Available" : "Waiting"))
            row("Clock synchronization",.string(syncText))
            row("Reported read errors",.integer(Int64(w["issues"].items.count + s["errors"].items.count)))
            Button("Run checks again") { Task { await remote.refresh(); await remote.readSection() } }.disabled(remote.busy)
            Divider()
            Text("Save the selected card’s configuration and diagnostic readings. Restore settings individually from the corresponding tabs.").foregroundStyle(.secondary)
            Button("Save configuration snapshot…") { export(report,name:"TimeCard-configuration.json") }
        }
    }
}

private extension RemoteControlCenterView {
    func sa5xReadout(_ record: RemoteRecord) -> some View {
        let v = record.value["readback"]
        let data = v.fields.compactMapValues { $0.string.map(RemoteJSON.clean) }
        let sample = SA53Snapshot(capturedAt: record.received, serviceID: UInt64(record.value["service"].string ?? "") ?? 0,
                                  values: data, warnings: v["issues"].items.map(\.display))
        let temperature = sample.number("Temperature").map { String(format: "%.2f °C", $0 / 1000) }
        let voltage = sample.number("PowerSupply").map { String(format: "%.3f V", $0 / 1000) }
        let progress = sample.integer("LockProgress").map { "Progress \($0)%" } ?? "Progress unavailable"
        let missing = v["unsupported"].items.map { key -> String in
            switch key.string {
            case "pn?": return "Part number"
            case "TotalLocktime": return "Cumulative lock time"
            default: return field(key.display)
            }
        }
        func state(_ key: String, _ yes: String, _ no: String) -> String {
            sample.boolean(key).map { $0 ? yes : no } ?? "Unavailable"
        }
        return VStack(alignment: .leading,spacing: 12) {
            recordAge(record)
            ClockLoopDiagram.sa53(sample, historical: !remote.connected || !sample.isFresh(at: .now))
            HStack {
                metric("INTERNAL LOCK",state("Locked","Locked","Acquiring"),progress,"atom",sample.boolean("Locked") == true ? .green : .orange)
                metric("PPS INPUT",state("PpsInDetected","Detected","Absent"),state("Disciplining","Discipline enabled","Discipline off"),"waveform.path.ecg",.blue)
                metric("TEMPERATURE",temperature ?? "Unavailable",voltage ?? "Supply unavailable","thermometer.medium",.pink)
            }
            row("Alarms",.string(sample.alarmDescription))
            row("Discipline lock",.string(state("DisciplineLocked","Locked","Unlocked")))
            row("Phase metering",.string(state("PhaseMetering","Enabled","Disabled")))
            if let phase = sample.phaseMeasurement {
                row("Diagnostic phase",.string(String(format:"%.3f ns",phase)))
            }
            Text(sample.phaseQualification).font(.caption).foregroundStyle(.secondary)
            if let part = data["pn?"] { row("Part number",.string(part)) }
            row("Serial number",v["serial?"])
            row("Firmware",v["swrev?"])
            if let seconds = sample.integer("TotalRuntime"), seconds >= 0 {
                row("Run time",.string("\(seconds / 86400) d \(seconds / 3600 % 24) h \(seconds / 60 % 60) min"))
            }
            if let seconds = sample.integer("TotalLocktime") { row("Cumulative lock time",.string("\(seconds) s")) }
            if !missing.isEmpty {
                Text("Unavailable on this clock · " + missing.joined(separator:", ")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(sample.warnings.enumerated()),id: \.offset) { _, message in
                Text(message).foregroundStyle(.orange).textSelection(.enabled)
            }
            DisclosureGroup("Raw clock response") { jsonRows(v) }
            Button("Export clock snapshot…") {
                var result = record.value.fields
                result["received"] = .string(record.received.ISO8601Format())
                export(.object(result),name:"TimeCard-SA5x.json")
            }
        }
    }
}
