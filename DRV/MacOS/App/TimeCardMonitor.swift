/* SPDX-License-Identifier: BSD-3-Clause */

import Foundation
import IOKit

enum TimeCardMonitorState: Equatable, Sendable {
    case discovering
    case noService
    case connected
    case accessUnavailable
    case failed
}

struct SamplingWindowPoint: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let nanoseconds: Double
}

struct SensorHistoryPoint: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let series: String
    let value: Double
}

enum TimeCardSessionLogSeverity: String, Equatable, Sendable {
    case info = "Info"
    case success = "Success"
    case warning = "Warning"
    case error = "Error"
}

struct TimeCardSessionLogEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let severity: TimeCardSessionLogSeverity
    let category: String
    let message: String
}

enum TimeCardSelfTestSeverity: String, Equatable, Sendable {
    case pass = "Pass"
    case warning = "Warning"
    case fail = "Fail"
    case gated = "Gated"
    case waiting = "Waiting"
}

struct TimeCardSelfTestItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let severity: TimeCardSelfTestSeverity
    let detail: String

    init(
        _ name: String,
        severity: TimeCardSelfTestSeverity,
        detail: String
    ) {
        self.id = name
        self.name = name
        self.severity = severity
        self.detail = detail
    }

    var state: String {
        severity.rawValue
    }
}

struct TimeCardSelfTestReport: Equatable, Sendable {
    let runAt: Date
    let items: [TimeCardSelfTestItem]

    var passCount: Int {
        items.filter { $0.severity == .pass }.count
    }

    var warningCount: Int {
        items.filter { $0.severity == .warning }.count
    }

    var failCount: Int {
        items.filter { $0.severity == .fail }.count
    }

    var gatedCount: Int {
        items.filter { $0.severity == .gated }.count
    }

    var attentionCount: Int {
        warningCount + failCount
    }

    var overallState: String {
        if failCount > 0 { return "Fail" }
        if warningCount > 0 { return "Warning" }
        if passCount > 0 { return "Pass" }
        return "Waiting"
    }

    var summary: String {
        if failCount > 0 {
            return "\(failCount) failed check(s), \(warningCount) warning(s)"
        }
        if warningCount > 0 {
            return "\(warningCount) warning(s), \(passCount) passed check(s)"
        }
        if gatedCount > 0 {
            return "\(passCount) passed, \(gatedCount) gated by FPGA or ABI"
        }
        return "\(passCount) passed check(s)"
    }
}

private struct TimeCardLEDPolicyResult: Sendable {
    let states: [TimeCardLEDState]
    let routes: [TimeCardSMARoute]
}

private struct TimeCardUARTPollReadResult: Sendable {
    let write: TimeCardUARTWriteResult
    let read: TimeCardUARTReadResult?
}

private enum TimeCardSelfTestOutcome: Sendable {
    case success(
        snapshot: TimeCardDeviceSnapshot,
        sensors: TimeCardSensorSnapshot?,
        sensorError: String?,
        routes: [TimeCardSMARoute],
        smaError: String?,
        i2cStatus: TimeCardI2CStatusSnapshot?,
        i2cMux: TimeCardI2CMuxSnapshot?,
        ledStates: [TimeCardLEDState],
        i2cError: String?,
        uartObservation: TimeCardUARTObservation?,
        uartError: String?,
        report: TimeCardSelfTestReport
    )
    case failure(report: TimeCardSelfTestReport, message: String)
}

private enum TimeCardRefreshOutcome: Sendable {
    case success(
        services: [TimeCardServiceDescriptor],
        selected: TimeCardServiceDescriptor,
        snapshot: TimeCardDeviceSnapshot,
        sensors: TimeCardSensorSnapshot?,
        sensorError: String?,
        i2cStatus: TimeCardI2CStatusSnapshot?,
        i2cMux: TimeCardI2CMuxSnapshot?,
        ledStates: [TimeCardLEDState],
        i2cError: String?
    )
    case failure(
        services: [TimeCardServiceDescriptor],
        selected: TimeCardServiceDescriptor?,
        error: TimeCardClientError
    )
    case unexpected(String)
}

@MainActor
final class TimeCardMonitor: ObservableObject {
    @Published private(set) var state: TimeCardMonitorState = .discovering
    @Published private(set) var remoteSuspended = false
    @Published private(set) var externalIOBusy = false
    @Published private(set) var services: [TimeCardServiceDescriptor] = []
    @Published private(set) var selectedServiceID: UInt64?
    @Published private(set) var snapshot: TimeCardDeviceSnapshot?
    @Published private(set) var errorMessage = ""
    @Published private(set) var recoverySuggestion = ""
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var samplingWindowHistory: [SamplingWindowPoint] = []
    @Published private(set) var telemetryHistory: [TimeCardTelemetrySample] = []
    @Published private(set) var telemetryRecording: TimeCardTelemetryRecording?
    @Published private(set) var commandInProgress = false
    @Published private(set) var commandMessage = ""
    @Published private(set) var configurationProfile: TimeCardConfigurationProfile?
    @Published private(set) var profileState: TimeCardProfileState?
    @Published private(set) var profilePlan: TimeCardProfilePlan?
    @Published private(set) var profileReport: TimeCardProfileApplyReport?
    @Published private(set) var profileOperationInProgress = false
    @Published private(set) var peripheralOperationInProgress = false
    @Published private(set) var profileMessage = ""
    @Published private(set) var windowsProfileReviews: [WindowsProfileReview] = []
    @Published private(set) var clockControl: TimeCardClockControlState?
    @Published private(set) var frequencyStates: [TimeCardFrequencyState] = []
    @Published private(set) var ptmSample: TimeCardPTMSample?
    @Published private(set) var ptmError = ""
    @Published private(set) var ppsStates: [TimeCardPPSState] = []
    @Published private(set) var ppsErrors: [String] = []
    @Published private(set) var timingRefreshInProgress = false
    @Published private(set) var timingMessage = ""
    @Published private(set) var clockControlError = ""
    @Published private(set) var frequencyError = ""
    @Published private(set) var smaRoutes: [TimeCardSMARoute] = []
    @Published private(set) var smaMessage = ""
    @Published private(set) var sensorTelemetry: TimeCardSensorSnapshot?
    @Published private(set) var sensorMessage = ""
    @Published private(set) var sensorHistory: [SensorHistoryPoint] = []
    @Published private(set) var i2cStatus: TimeCardI2CStatusSnapshot?
    @Published private(set) var i2cMux: TimeCardI2CMuxSnapshot?
    @Published private(set) var ledStates: [TimeCardLEDState] = []
    @Published private(set) var automaticLEDEnabled = AutomaticLEDPolicyState.enabled(in: .standard)
    @Published private(set) var automaticLEDBusy = false
    @Published private(set) var automaticLEDMessage = "Waiting for a connected Time Card."
    @Published private(set) var i2cMessage = ""
    @Published private(set) var i2cScanResults: [TimeCardI2CProbeResult] = []
    @Published private(set) var i2cTransfer: TimeCardI2CTransferSnapshot?
    @Published private(set) var i2cOperationInProgress = false
    @Published private(set) var i2cOperationMessage = ""
    @Published private(set) var selfTestReport: TimeCardSelfTestReport?
    @Published private(set) var selfTestInProgress = false
    @Published private(set) var selfTestMessage = ""
    @Published private(set) var serialPorts: [TimeCardSerialPort] = []
    @Published private(set) var serialRefreshInProgress = false
    @Published private(set) var serialMessage = ""
    @Published private(set) var serialCapture: TimeCardSerialCapture?
    @Published private(set) var serialCaptureInProgress = false
    @Published private(set) var nativeSerialSessionInProgress = false
    @Published private(set) var timeReferenceSessionInProgress = false
    @Published private(set) var uartObservation: TimeCardUARTObservation?
    @Published private(set) var uartReadResult: TimeCardUARTReadResult?
    @Published private(set) var uartWriteResult: TimeCardUARTWriteResult?
    @Published private(set) var uartCapture: TimeCardUARTCapture?
    @Published private(set) var uartCaptureInProgress = false
    @Published private(set) var uartOperationInProgress = false
    @Published private(set) var uartMessage = ""
    @Published private(set) var sessionLog: [TimeCardSessionLogEntry] = []

    private var refreshTimer: Timer?
    private var nextAutomaticAttempt = Date.distantPast
    private var selectionGeneration: UInt64 = 0
    private var refreshInProgress = false
    private var motionIOInProgress = false
    private var automaticLEDState = AutomaticLEDPolicyState()
    private var manualRefreshPending = false
    private var uartCaptureTask: Task<Void, Never>?
    private let historyCapacity = 120
    private let sessionLogCapacity = 300
    private var lastLoggedServiceID: UInt64?
    private var lastLoggedSyncState = ""
    private var lastLoggedFailure = ""

    init(startLocal: Bool = true) {
        appendSessionLog(
            severity: .info,
            category: "App",
            message: "Time Card Studio started."
        )
        remoteSuspended = !startLocal
        if startLocal {
            refresh()
            refreshSerialPorts()
        } else { state = .noService }
        refreshTimer = Timer.scheduledTimer(
            withTimeInterval: 1.0, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.automaticRefresh()
            }
        }
    }

    // Switching transport must not drop an in-flight local write or serial lease.
    // Remote identifiers never enter this monitor or its IOKit clients.
    func suspendLocalForRemote() -> Bool {
        guard !commandInProgress, !profileOperationInProgress, !peripheralOperationInProgress,
              !automaticLEDBusy, !i2cOperationInProgress, !selfTestInProgress,
              !serialCaptureInProgress, !nativeSerialSessionInProgress, !timeReferenceSessionInProgress,
              !uartOperationInProgress, !uartCaptureInProgress, !timingRefreshInProgress,
              !refreshInProgress, !motionIOInProgress else { return false }
        remoteSuspended = true; externalIOBusy = false
        selectionGeneration &+= 1
        manualRefreshPending = false
        stopTelemetryRecording(reason: "Switched to remote hardware")
        snapshot = nil; selectedServiceID = nil; services = []; state = .noService; lastUpdated = nil
        samplingWindowHistory = []; telemetryHistory = []; sensorHistory = []
        clearTimingState(); automaticLEDState.reset()
        smaRoutes = []; sensorTelemetry = nil; i2cStatus = nil; i2cMux = nil; ledStates = []
        i2cScanResults = []; i2cTransfer = nil; selfTestReport = nil
        profileState = nil; profilePlan = nil; profileReport = nil
        uartObservation = nil; uartReadResult = nil; uartWriteResult = nil; uartCapture = nil
        serialCapture = nil; serialPorts = []
        appendSessionLog(severity: .info, category: "Connection", message: "Local hardware monitoring suspended for remote mode.")
        return true
    }

    func resumeLocal() {
        guard remoteSuspended else { return }
        remoteSuspended = false; externalIOBusy = false; state = .discovering
        refresh(); refreshSerialPorts()
    }

    func selectService(_ serviceID: UInt64) {
        guard !remoteSuspended else { return }
        guard !motionIOInProgress, !profileOperationInProgress, !peripheralOperationInProgress, services.contains(where: { $0.id == serviceID }),
              selectedServiceID != serviceID else {
            return
        }
        selectedServiceID = serviceID
        selectionGeneration &+= 1
        automaticLEDState.reset()
        clearTimingState()
        stopTelemetryRecording(reason: "Active Time Card changed")
        telemetryHistory.removeAll(keepingCapacity: true)
        snapshot = nil
        samplingWindowHistory.removeAll(keepingCapacity: true)
        smaRoutes.removeAll(keepingCapacity: true)
        sensorTelemetry = nil
        sensorHistory.removeAll(keepingCapacity: true)
        i2cStatus = nil
        i2cMux = nil
        ledStates.removeAll(keepingCapacity: true)
        i2cMessage = ""
        i2cScanResults.removeAll(keepingCapacity: true)
        i2cTransfer = nil
        i2cOperationMessage = ""
        uartCaptureTask?.cancel()
        uartCaptureTask = nil
        uartCaptureInProgress = false
        uartCapture = nil
        uartObservation = nil
        uartReadResult = nil
        uartWriteResult = nil
        uartMessage = ""
        selfTestReport = nil
        selfTestMessage = ""
        appendSessionLog(
            severity: .info,
            category: "Device",
            message: "Selected Time Card service \(serviceID)."
        )
        refresh()
    }

    func refreshSerialPorts() {
        guard !remoteSuspended, !serialRefreshInProgress else { return }
        serialRefreshInProgress = true
        serialMessage = "Refreshing macOS serial ports..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: "Refreshing macOS serial port inventory."
        )

        Task { [weak self] in
            let ports = await Task.detached(priority: .utility) {
                TimeCardClient.listSerialPorts()
            }.value

            guard let self else { return }
            self.serialRefreshInProgress = false
            self.serialPorts = ports
            self.serialMessage = ports.isEmpty
                ? "No macOS serial ports were found."
                : "\(ports.count) macOS serial port(s) found."
            self.appendSessionLog(
                severity: ports.isEmpty ? .warning : .success,
                category: "UART",
                message: self.serialMessage
            )
        }
    }

    func captureSerialPreview(portPath: String, baudRate: UInt32) {
        guard !remoteSuspended, !motionIOInProgress, !serialCaptureInProgress, !nativeSerialSessionInProgress, !timeReferenceSessionInProgress else { return }
        serialCaptureInProgress = true
        serialCapture = nil
        serialMessage = "Capturing serial preview from \(portPath)..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: "Starting bounded preview from \(portPath) at \(baudRate) baud."
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardSerialCapture, Error>.success(
                        try TimeCardClient.captureSerialPreview(
                            portPath: portPath,
                            baudRate: baudRate
                        )
                    )
                } catch {
                    return Result<TimeCardSerialCapture, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.serialCaptureInProgress = false
            switch result {
            case .success(let capture):
                self.serialCapture = capture
                self.serialMessage =
                    "Captured \(capture.byteCount) byte(s) from \(capture.portPath)."
                self.appendSessionLog(
                    severity: capture.byteCount == 0 ? .warning : .success,
                    category: "UART",
                    message: self.serialMessage
                )
            case .failure(let error):
                self.serialMessage =
                    "Serial preview failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "UART",
                    message: self.serialMessage
                )
            }
        }
    }

    func beginNativeSerialSession() -> Bool {
        guard !remoteSuspended, !motionIOInProgress, !nativeSerialSessionInProgress, !serialCaptureInProgress, !timeReferenceSessionInProgress else { return false }
        nativeSerialSessionInProgress = true
        return true
    }

    func endNativeSerialSession() { nativeSerialSessionInProgress = false }

    func configureUART(port: TimeCardUARTPort, baudRate: UInt32) {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !uartOperationInProgress && !uartCaptureInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            uartMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.supportsUART == true else {
            uartMessage = "Hardware UART is not advertised by this driver."
            return
        }

        uartOperationInProgress = true
        uartMessage = "Configuring \(port.label) for \(baudRate) baud..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    try TimeCardClient.configureUART(
                        for: descriptor,
                        port: port,
                        baudRate: baudRate
                    )
                    return Result<Void, Error>.success(())
                } catch {
                    return Result<Void, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.uartOperationInProgress = false
            switch result {
            case .success:
                self.uartMessage = "\(port.label) configured for \(baudRate) baud, 8N1."
                self.appendSessionLog(
                    severity: .success,
                    category: "UART",
                    message: self.uartMessage
                )
            case .failure(let error):
                self.uartMessage =
                    "\(port.label) configure failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "UART",
                    message: self.uartMessage
                )
            }
        }
    }

    func observeUART(port: TimeCardUARTPort) {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !uartOperationInProgress && !uartCaptureInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            uartMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.supportsUART == true else {
            uartMessage = "Hardware UART is not advertised by this driver."
            return
        }

        uartOperationInProgress = true
        uartMessage = "Observing \(port.label) UART activity..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardUARTObservation, Error>.success(
                        try TimeCardClient.observeUART(
                            for: descriptor,
                            port: port,
                            timeoutMilliseconds: 250
                        )
                    )
                } catch {
                    return Result<TimeCardUARTObservation, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.uartOperationInProgress = false
            switch result {
            case .success(let observation):
                self.uartObservation = observation
                self.uartMessage = observation.summary
                self.appendSessionLog(
                    severity: observation.hasActivity ? .success : .warning,
                    category: "UART",
                    message: self.uartMessage
                )
            case .failure(let error):
                self.uartMessage =
                    "\(port.label) observe failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "UART",
                    message: self.uartMessage
                )
            }
        }
    }

    func readUART(
        port: TimeCardUARTPort,
        maximumBytes: UInt32 = 256,
        timeoutMilliseconds: UInt32 = 500
    ) {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !uartOperationInProgress && !uartCaptureInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            uartMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.supportsUART == true else {
            uartMessage = "Hardware UART is not advertised by this driver."
            return
        }

        uartOperationInProgress = true
        uartMessage = "Reading \(port.label) UART bytes..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardUARTReadResult, Error>.success(
                        try TimeCardClient.readUART(
                            for: descriptor,
                            port: port,
                            maximumBytes: maximumBytes,
                            timeoutMilliseconds: timeoutMilliseconds
                        )
                    )
                } catch {
                    return Result<TimeCardUARTReadResult, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.uartOperationInProgress = false
            switch result {
            case .success(let transfer):
                self.uartReadResult = transfer
                self.uartMessage =
                    "\(port.label) returned \(transfer.byteCount) byte(s), LSR \(transfer.lineStatusText)."
                self.appendSessionLog(
                    severity: transfer.byteCount == 0 ? .warning : .success,
                    category: "UART",
                    message: self.uartMessage
                )
            case .failure(let error):
                self.uartMessage =
                    "\(port.label) read failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "UART",
                    message: self.uartMessage
                )
            }
        }
    }

    func writeUART(
        port: TimeCardUARTPort,
        bytes: [UInt8],
        label: String = "UART bytes",
        timeoutMilliseconds: UInt32 = 500
    ) {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !uartOperationInProgress && !uartCaptureInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            uartMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.supportsUARTWrite == true else {
            uartMessage = "Hardware UART write requires DriverKit ABI v9."
            return
        }

        uartOperationInProgress = true
        uartMessage = "Writing \(label) to \(port.label)..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardUARTWriteResult, Error>.success(
                        try TimeCardClient.writeUART(
                            for: descriptor,
                            port: port,
                            bytes: bytes,
                            timeoutMilliseconds: timeoutMilliseconds
                        )
                    )
                } catch {
                    return Result<TimeCardUARTWriteResult, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.uartOperationInProgress = false
            switch result {
            case .success(let transfer):
                self.uartWriteResult = transfer
                self.uartMessage =
                    "\(label) \(transfer.complete ? "sent" : "partially sent"): \(transfer.summary)."
                self.appendSessionLog(
                    severity: transfer.complete ? .success : .warning,
                    category: "UART",
                    message: self.uartMessage
                )
            case .failure(let error):
                self.uartMessage =
                    "\(label) write failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "UART",
                    message: self.uartMessage
                )
            }
        }
    }

    func writeUARTAndRead(
        port: TimeCardUARTPort,
        bytes: [UInt8],
        label: String,
        writeTimeoutMilliseconds: UInt32 = 500,
        readAttempts: Int = 6,
        readTimeoutMilliseconds: UInt32 = 250
    ) {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !uartOperationInProgress && !uartCaptureInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            uartMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.supportsUARTWrite == true else {
            uartMessage = "Hardware UART write requires DriverKit ABI v9."
            return
        }

        uartOperationInProgress = true
        uartMessage = "Sending \(label) and waiting for \(port.label) response..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    let write = try TimeCardClient.writeUART(
                        for: descriptor,
                        port: port,
                        bytes: bytes,
                        timeoutMilliseconds: writeTimeoutMilliseconds
                    )
                    var lastRead: TimeCardUARTReadResult?
                    if write.complete {
                        for _ in 0..<max(1, readAttempts) {
                            try await Task.sleep(nanoseconds: 150_000_000)
                            let read = try TimeCardClient.readUART(
                                for: descriptor,
                                port: port,
                                maximumBytes: 256,
                                timeoutMilliseconds: readTimeoutMilliseconds
                            )
                            lastRead = read
                            if read.byteCount > 0 {
                                break
                            }
                        }
                    }
                    return Result<TimeCardUARTPollReadResult, Error>.success(
                        TimeCardUARTPollReadResult(write: write, read: lastRead)
                    )
                } catch {
                    return Result<TimeCardUARTPollReadResult, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.uartOperationInProgress = false
            switch result {
            case .success(let pollResult):
                self.uartWriteResult = pollResult.write
                if let read = pollResult.read {
                    self.uartReadResult = read
                }
                let captured = pollResult.read?.byteCount ?? 0
                self.uartMessage = captured > 0
                    ? "\(label) sent; captured \(captured) response byte(s)."
                    : "\(label) sent; no response bytes captured in the read window."
                self.appendSessionLog(
                    severity: captured > 0 ? .success : .warning,
                    category: "UART",
                    message: self.uartMessage
                )
            case .failure(let error):
                self.uartMessage =
                    "\(label) poll/read failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "UART",
                    message: self.uartMessage
                )
            }
        }
    }

    func startUARTCapture(
        port: TimeCardUARTPort,
        baudRate: UInt32,
        durationSeconds: Double
    ) {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !uartOperationInProgress && !uartCaptureInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            uartMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.supportsUART == true else {
            uartMessage = "Hardware UART is not advertised by this driver."
            return
        }

        uartCaptureTask?.cancel()
        uartCapture = nil
        uartCaptureInProgress = true
        uartMessage =
            "Capturing \(port.label) UART for \(Int(durationSeconds)) s at \(baudRate) baud..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )

        let generation = selectionGeneration
        uartCaptureTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let capture = try TimeCardClient.captureUART(
                    for: descriptor,
                    port: port,
                    baudRate: baudRate,
                    durationSeconds: durationSeconds,
                    progress: { partialCapture in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.selectionGeneration == generation,
                                  self.uartCaptureInProgress else {
                                return
                            }
                            self.uartCapture = partialCapture
                            if !partialCapture.data.isEmpty {
                                self.uartReadResult = TimeCardUARTReadResult(
                                    port: partialCapture.port,
                                    timeoutMilliseconds: 0,
                                    lineStatus: partialCapture.lastLineStatus,
                                    data: Array(partialCapture.data.prefix(256))
                                )
                            }
                            self.uartMessage =
                                "\(partialCapture.port.label) capture running: "
                                    + "\(partialCapture.byteCount) byte(s), "
                                    + "\(partialCapture.readCount) read window(s), "
                                    + "LSR \(partialCapture.lineStatusText)."
                        }
                    }
                )
                await MainActor.run { [weak self] in
                    guard let self, self.selectionGeneration == generation else {
                        return
                    }
                    self.uartCaptureTask = nil
                    self.uartCaptureInProgress = false
                    self.uartCapture = capture
                    self.uartReadResult = TimeCardUARTReadResult(
                        port: capture.port,
                        timeoutMilliseconds: 0,
                        lineStatus: capture.lastLineStatus,
                        data: Array(capture.data.prefix(256))
                    )
                    self.uartMessage =
                        "\(capture.port.label) capture \(capture.stopReason.lowercased()): "
                            + "\(capture.byteCount) byte(s), "
                            + "\(capture.readCount) read window(s), "
                            + "LSR \(capture.lineStatusText)."
                    self.appendSessionLog(
                        severity: capture.byteCount == 0 ? .warning : .success,
                        category: "UART",
                        message: self.uartMessage
                    )
                }
            } catch {
                let detail = error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self, self.selectionGeneration == generation else {
                        return
                    }
                    self.uartCaptureTask = nil
                    self.uartCaptureInProgress = false
                    self.uartMessage = "\(port.label) capture failed: \(detail)"
                    self.appendSessionLog(
                        severity: .error,
                        category: "UART",
                        message: self.uartMessage
                    )
                }
            }
        }
    }

    func stopUARTCapture() {
        guard uartCaptureInProgress else { return }
        uartCaptureTask?.cancel()
        uartMessage = "Stopping UART capture after the current read window..."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )
    }

    func clearUARTCapture() {
        uartCapture = nil
        uartMessage = "UART capture cleared."
        appendSessionLog(
            severity: .info,
            category: "UART",
            message: uartMessage
        )
    }

    func clearSessionLog() {
        sessionLog.removeAll(keepingCapacity: true)
        appendSessionLog(
            severity: .info,
            category: "App",
            message: "Session log cleared."
        )
    }

    func startTelemetryRecording() {
        guard snapshot != nil, telemetryRecording == nil else { return }
        telemetryRecording = TimeCardTelemetryRecording(startedAt: Date())
        appendSessionLog(severity: .info, category: "Telemetry", message: "Session recording started.")
    }

    func stopTelemetryRecording(reason: String = "Stopped by operator") {
        guard telemetryRecording?.isRecording == true else { return }
        telemetryRecording?.stop(reason: reason)
        appendSessionLog(severity: .info, category: "Telemetry", message: "Recording stopped: \(reason).")
    }

    func clearTelemetryRecording() {
        guard telemetryRecording?.isRecording != true else { return }
        telemetryRecording = nil
    }

    private func appendTelemetry(_ current: TimeCardDeviceSnapshot, sensors: TimeCardSensorSnapshot?) {
        let direct = liveGNSSCounts.flatMap { value in
            TimeSyncMonotonic.now() - value.received <= 3 ? value : nil
        }
        var temperatures: [String: Double] = [:]
        for reading in sensors?.validReadings ?? [] {
            if let temperature = reading.temperatureCelsius {
                temperatures[String(format: "%@ 0x%02x", reading.kind.label, reading.address)] = temperature
            }
        }
        let sample = TimeCardTelemetrySample(
            timestamp: Date(), serviceID: String(current.service.id),
            samplingWindowNanoseconds: Double(current.sampleWindowNanoseconds),
            clockInSync: current.clockInSync,
            seenSatellites: direct?.seen ?? (current.satelliteDataValid == true ? current.seenSatellites.map(Int.init) : nil),
            lockedSatellites: direct?.used ?? (current.satelliteDataValid == true ? current.lockedSatellites.map(Int.init) : nil),
            temperaturesCelsius: temperatures,
            gnssSource: direct?.source ?? (current.satelliteDataValid == true ? "FPGA ToD" : nil)
        )
        telemetryHistory.append(sample)
        if telemetryHistory.count > 3600 { telemetryHistory.removeFirst(telemetryHistory.count - 3600) }
        let wasRecording = telemetryRecording?.isRecording == true
        telemetryRecording?.append(sample)
        if wasRecording && telemetryRecording?.isRecording == false {
            appendSessionLog(severity: .info, category: "Telemetry",
                             message: telemetryRecording?.stopReason ?? "Recording stopped.")
        }
    }

    func refresh() {
        nextAutomaticAttempt = .distantPast
        performRefresh()
    }

    private var liveGNSSCounts: (seen: Int, used: Int, source: String, received: Double)?
    func updateReceiverCounts(_ signals: [ReceiverSatelliteSignal]?, port: TimeCardUARTPort, received: Double) {
        liveGNSSCounts = signals.map { ($0.count, $0.filter { $0.usedInFix == true }.count, "UBX " + port.label, received) }
    }

    func setCardFromSystem() {
        guard !commandInProgress, !timeReferenceSessionInProgress else { return }
        guard let selectedServiceID else {
            commandMessage = "No Time Card is selected."
            return
        }
        guard let descriptor = services.first(where: { $0.id == selectedServiceID }) else {
            commandMessage = "The selected Time Card is no longer available."
            return
        }

        commandInProgress = true
        commandMessage = "Setting Time Card from macOS system time..."
        appendSessionLog(
            severity: .info,
            category: "Clock",
            message: commandMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    try TimeCardClient.setCardFromSystem(for: descriptor)
                    return Result<Void, Error>.success(())
                } catch {
                    return Result<Void, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.commandInProgress = false
            switch result {
            case .success:
                self.commandMessage = "Time Card clock was set from macOS system time."
                self.appendSessionLog(
                    severity: .success,
                    category: "Clock",
                    message: self.commandMessage
                )
                self.refresh()
            case .failure(let error):
                self.commandMessage = "Set-time failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "Clock",
                    message: self.commandMessage
                )
            }
        }
    }

    private func clearTimingState() {
        windowsProfileReviews = []
        profilePlan = nil
        profileState = nil
        clockControl = nil
        frequencyStates = []
        ppsStates = []; ppsErrors = []; ptmSample = nil; ptmError = ""
        clockControlError = ""
        frequencyError = ""
        timingMessage = ""
    }

    func refreshTiming() {
        guard !timingRefreshInProgress, !commandInProgress, state == .connected,
              let current = snapshot else { return }
        let generation = selectionGeneration
        let descriptor = current.service
        timingRefreshInProgress = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                let clock: Result<TimeCardClockControlState, Error>? = current.supportsClockSource
                    ? Result { try TimeCardClient.queryClockControl(for: descriptor) } : nil
                let frequencies: Result<[TimeCardFrequencyState], Error>? = current.supportsFrequency
                    ? Result { try TimeCardClient.queryFrequencies(for: descriptor) } : nil
                let pps: [Result<TimeCardPPSState, Error>] = current.supportsPPS
                    ? current.ppsCores.map { core in Result { try TimeCardClient.queryPPS(for: descriptor, core: core) } } : []
                let ptm: Result<TimeCardPTMSample, Error>? = current.supportsPTMQuery
                    ? Result { try TimeCardClient.queryPTM(for: descriptor) } : nil
                return (clock, frequencies, pps, ptm)
            }.value
            guard let self else { return }
            self.timingRefreshInProgress = false
            guard generation == self.selectionGeneration, descriptor.id == self.selectedServiceID,
                  self.state == .connected, !self.commandInProgress else { return }
            switch result.0 {
            case .success(let value): self.clockControl = value; self.clockControlError = ""
            case .failure(let error): self.clockControl = nil; self.clockControlError = error.localizedDescription
            case nil: self.clockControl = nil; self.clockControlError = ""
            }
            switch result.1 {
            case .success(let value): self.frequencyStates = value; self.frequencyError = ""
            case .failure(let error): self.frequencyStates = []; self.frequencyError = error.localizedDescription
            case nil: self.frequencyStates = []; self.frequencyError = ""
            }
            self.ptmSample = nil
            self.ptmError = ""
            switch result.3 {
            case .success(let value): self.ptmSample = value
            case .failure(let error): self.ptmError = error.localizedDescription
            case nil: break
            }
            self.ppsStates = []; self.ppsErrors = []
            for (index, entry) in result.2.enumerated() {
                switch entry {
                case .success(let value): self.ppsStates.append(value)
                case .failure(let error): self.ppsErrors.append("PPS \(current.ppsCores[index]): " + error.localizedDescription)
                }
            }
        }
    }

    func setClockSource(_ source: UInt32, expectedSource: UInt32, serviceID: UInt64) {
        guard snapshot?.supportsClockSource == true, clockControl?.supports(source) == true else { return }
        performTimingCommand(serviceID: serviceID, description: "Set clock source to \(TimeCardClockControlState.name(source))") { descriptor in
            _ = try TimeCardClient.setClockSource(for: descriptor, source: source, expectedSource: expectedSource)
        }
    }

    func setFrequency(counter: UInt32, seconds: UInt32, expectedControl: UInt32, serviceID: UInt64) {
        guard snapshot?.supportsFrequency == true else { return }
        performTimingCommand(serviceID: serviceID, description: "Set counter \(counter) interval to \(seconds) s") { descriptor in
            _ = try TimeCardClient.setFrequency(for: descriptor, counter: counter, seconds: seconds,
                                                expectedControl: expectedControl)
        }
    }

    private func performTimingCommand(serviceID: UInt64, description: String,
                                       operation: @escaping @Sendable (TimeCardServiceDescriptor) throws -> Void) {
        // A read that started while confirmation was open must not silently
        // discard the confirmed command. The driver serializes both operations.
        guard !commandInProgress, !timeReferenceSessionInProgress, state == .connected,
              selectedServiceID == serviceID,
              let descriptor = services.first(where: { $0.id == serviceID }) else { return }
        let generation = selectionGeneration
        commandInProgress = true
        timingMessage = description + "..."
        appendSessionLog(severity: .info, category: "Timing", message: timingMessage)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try operation(descriptor) }
            }.value
            guard let self else { return }
            self.commandInProgress = false
            guard generation == self.selectionGeneration, self.selectedServiceID == serviceID else {
                self.appendSessionLog(severity: .warning, category: "Timing",
                                      message: "Timing command finished for previous service \(serviceID): \(result).")
                return
            }
            switch result {
            case .success:
                self.timingMessage = description + ". Readback verified."
                self.appendSessionLog(severity: .success, category: "Timing", message: self.timingMessage)
            case .failure(let error):
                self.timingMessage = description + " failed: " + error.localizedDescription
                self.appendSessionLog(severity: .error, category: "Timing", message: self.timingMessage)
            }
            self.refreshTiming()
            self.refresh()
        }
    }

    func setPPS(baseline: TimeCardPPSState, settings: TimeCardPPSSettings, serviceID: UInt64) {
        guard snapshot?.supportsPPS == true else { return }
        performTimingCommand(serviceID: serviceID, description: "Configure " + baseline.title) { descriptor in
            _ = try TimeCardClient.setPPS(for: descriptor, baseline: baseline, settings: settings)
        }
    }

    func beginPeripheralOperation() -> Bool {
        guard !externalIOBusy, selectedServiceID.map({ !TimeCardIOLease.externallyBusy(service: $0) }) == true else { return false }
        guard state == .connected, !timeReferenceSessionInProgress, !commandInProgress, !profileOperationInProgress,
              !nativeSerialSessionInProgress, !refreshInProgress, !timingRefreshInProgress, !motionIOInProgress,
              !peripheralOperationInProgress, !selfTestInProgress, !i2cOperationInProgress,
              !uartOperationInProgress, !uartCaptureInProgress, !serialCaptureInProgress else { return false }
        peripheralOperationInProgress = true
        commandInProgress = true
        return true
    }
    // Short I2C reservations avoid disabling the entire UI on every IMU poll.
    func beginMotionOperation(serviceID: UInt64) -> Bool {
        guard !externalIOBusy, !TimeCardIOLease.externallyBusy(service: serviceID) else { return false }
        guard state == .connected, selectedServiceID == serviceID, !refreshInProgress,
              !motionIOInProgress, !i2cOperationInProgress, !commandInProgress,
              !profileOperationInProgress, !peripheralOperationInProgress, !selfTestInProgress,
              !timeReferenceSessionInProgress, !uartCaptureInProgress, !uartOperationInProgress,
              !nativeSerialSessionInProgress, !serialCaptureInProgress, !timingRefreshInProgress else { return false }
        motionIOInProgress = true
        i2cOperationInProgress = true
        return true
    }
    func endMotionOperation() {
        guard motionIOInProgress else { return }
        motionIOInProgress = false
        i2cOperationInProgress = false
        if manualRefreshPending {
            manualRefreshPending = false
            refresh()
        }
    }
    func recordMotionEvent(_ message: String, failed: Bool = false) {
        appendSessionLog(severity: failed ? .warning : .info, category: "Motion", message: message)
    }
    func waitForReceiverIO() async throws {
        // Receiver intent prevents another IMU transaction; drain any older read.
        while motionIOInProgress || refreshInProgress {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
    }
    func beginTimeReferenceSession() -> Bool {
        guard !timeReferenceSessionInProgress, !nativeSerialSessionInProgress, state == .connected, !commandInProgress,
              !profileOperationInProgress, !peripheralOperationInProgress, !selfTestInProgress,
              (!i2cOperationInProgress || motionIOInProgress), !uartOperationInProgress, !uartCaptureInProgress,
              !serialCaptureInProgress else { return false }
        timeReferenceSessionInProgress = true
        appendSessionLog(severity: .info, category: "Time", message: "Live GNSS time qualification started. System-clock writes are disabled.")
        return true
    }
    func endTimeReferenceSession() {
        timeReferenceSessionInProgress = false
        appendSessionLog(severity: .info, category: "Time", message: "GNSS time qualification stopped; live evidence invalidated.")
    }
    func endPeripheralOperation(_ message: String, failed: Bool) {
        peripheralOperationInProgress = false
        commandInProgress = false
        appendSessionLog(severity: failed ? .error : .info, category: "Peripherals", message: message)
    }

    func stageProfile(_ profile: TimeCardConfigurationProfile) {
        guard !profileOperationInProgress else { return }
        do {
            try profile.validate()
            configurationProfile = profile
            profilePlan = nil
            profileMessage = "Profile staged. Preview against the selected card before applying."
        } catch { profileMessage = error.localizedDescription }
    }

    func editProfile(_ profile: TimeCardConfigurationProfile) {
        guard !profileOperationInProgress else { return }
        configurationProfile = profile
        profilePlan = nil
        do {
            try profile.validate()
            profileMessage = "Profile edited. Preview again before applying."
        } catch { profileMessage = error.localizedDescription }
    }

    func captureProfile() {
        runProfileOperation("Capture current configuration") { backend in
            let (profile, state) = try backend.capture(name: "Time Card configuration")
            return .capture(profile, state)
        }
    }

    func inspectWindowsProfiles(_ data: Data) {
        windowsProfileReviews = []
        runProfileOperation("Inspect Windows profiles (read-only)") { backend in
            let sources = try WindowsConfigurationProfile.decode(data)
            let (_, state) = try backend.capture(name: "Windows import destination")
            return .windowsImport(sources.map { $0.review(for: state) }, state)
        }
    }

    func stageWindowsProfile(_ review: WindowsProfileReview) {
        guard review.blockers.isEmpty, review.serviceID == selectedServiceID,
              let profile = review.profile else {
            profileMessage = "Import is blocked or the destination card changed. Inspect the XML again."
            return
        }
        stageProfile(profile)
    }

    func previewProfile() {
        guard let profile = configurationProfile else { return }
        profilePlan = nil
        runProfileOperation("Preview profile") { backend in
            .preview(try TimeCardProfilePlan.create(profile: profile, state: backend.read()))
        }
    }

    func applyProfile() {
        guard let plan = profilePlan, plan.canApply, plan.baseline.serviceID == selectedServiceID else { return }
        runProfileOperation("Apply profile: " + plan.profile.name) { backend in
            .applied(TimeCardProfileEngine.apply(plan, backend: backend))
        }
    }

    private enum ProfileOperationResult: Sendable {
        case capture(TimeCardConfigurationProfile, TimeCardProfileState)
        case preview(TimeCardProfilePlan)
        case applied(TimeCardProfileApplyReport)
        case windowsImport([WindowsProfileReview], TimeCardProfileState)
    }

    private func runProfileOperation(_ description: String,
        operation: @escaping @Sendable (TimeCardLiveProfileBackend) throws -> ProfileOperationResult) {
        guard !timeReferenceSessionInProgress, !profileOperationInProgress, !commandInProgress, !i2cOperationInProgress,
              !selfTestInProgress, !uartOperationInProgress, !uartCaptureInProgress,
              !serialCaptureInProgress, !timingRefreshInProgress else {
            profileMessage = "Wait for the current operation or stop capture before working with profiles."
            return
        }
        guard state == .connected, let descriptor = selectedDescriptor else {
            profileMessage = "Connect a Time Card before capturing, previewing, or applying."
            return
        }
        let generation = selectionGeneration
        profileOperationInProgress = true
        commandInProgress = true
        profileMessage = description + "..."
        appendSessionLog(severity: .info, category: "Profiles", message: profileMessage)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try operation(TimeCardLiveProfileBackend(descriptor: descriptor)) }
            }.value
            guard let self else { return }
            self.profileOperationInProgress = false
            self.commandInProgress = false
            // Preserve recovery evidence even if the card disconnected while applying.
            if case .success(.applied(let report)) = result {
                self.profileReport = report
                for event in report.events {
                    self.appendSessionLog(severity: report.successful ? .success : .error, category: "Profiles", message: event)
                }
            }
            guard generation == self.selectionGeneration, self.selectedServiceID == descriptor.id else {
                self.profilePlan = nil
                self.profileMessage = "The selected card changed during the operation. Any apply report has been preserved. Review it and preview again."
                self.appendSessionLog(severity: .warning, category: "Profiles", message: self.profileMessage)
                return
            }
            switch result {
            case .success(.windowsImport(let reviews, let state)):
                self.windowsProfileReviews = reviews
                self.profileState = state
                self.profilePlan = nil
                self.profileMessage = "Inspected \(reviews.count) Windows profile(s). No settings were staged or applied. Select a compatible entry below."
            case .success(.capture(let profile, let state)):
                self.configurationProfile = profile
                self.profileState = state
                self.profilePlan = nil
                self.profileMessage = "Captured \(profile.settings.count) settings with two matching readbacks. Save JSON to keep this profile."
            case .success(.preview(let plan)):
                self.profilePlan = plan
                self.profileState = plan.baseline
                self.profileMessage = plan.canApply
                    ? "Preview ready: \(plan.changes.count) change(s). Valid for two minutes."
                    : "Preview blocked: " + plan.blockers.joined(separator: " ")
            case .success(.applied(let report)):
                self.profilePlan = nil
                self.profileMessage = "Profile result: " + report.outcome.rawValue + ". " + (report.events.last ?? "")
            case .failure(let error):
                self.profilePlan = nil
                self.profileMessage = description + " failed: " + error.localizedDescription
            }
            self.appendSessionLog(severity: .info, category: "Profiles", message: self.profileMessage)
            self.refresh()
            self.refreshTiming()
        }
    }

    func refreshSMA() {
        guard let descriptor = selectedDescriptor else {
            smaMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.capabilityNames.contains("SMA") == true else {
            smaRoutes = []
            smaMessage = "SMA routing is not advertised by this driver."
            return
        }

        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                do {
                    return Result<[TimeCardSMARoute], Error>.success(
                        try TimeCardClient.querySMARoutes(for: descriptor)
                    )
                } catch {
                    return Result<[TimeCardSMARoute], Error>.failure(error)
                }
            }.value

            guard let self else { return }
            switch result {
            case .success(let routes):
                self.smaRoutes = routes
                self.smaMessage = "SMA connector states refreshed."
                self.appendSessionLog(
                    severity: .success,
                    category: "SMA",
                    message: self.smaMessage
                )
            case .failure(let error):
                self.smaMessage = "SMA refresh failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "SMA",
                    message: self.smaMessage
                )
            }
        }
    }

    func setSMARoute(
        connector: UInt32,
        direction: TimeCardSMADirection,
        function: UInt32
    ) {
        guard !commandInProgress, !timeReferenceSessionInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            smaMessage = "No Time Card is selected."
            return
        }

        commandInProgress = true
        smaMessage = "Applying SMA \(connector) route..."
        appendSessionLog(
            severity: .info,
            category: "SMA",
            message: smaMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardSMARoute, Error>.success(
                        try TimeCardClient.setSMARoute(
                            for: descriptor,
                            connector: connector,
                            direction: direction,
                            function: function
                        )
                    )
                } catch {
                    return Result<TimeCardSMARoute, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.commandInProgress = false
            switch result {
            case .success(let route):
                var routes = self.smaRoutes
                if let index = routes.firstIndex(where: { $0.connector == route.connector }) {
                    routes[index] = route
                } else {
                    routes.append(route)
                    routes.sort { $0.connector < $1.connector }
                }
                self.smaRoutes = routes
                self.smaMessage = "SMA \(route.connector) route applied and verified."
                self.appendSessionLog(
                    severity: .success,
                    category: "SMA",
                    message: self.smaMessage
                )
                self.refresh()
            case .failure(let error):
                self.smaMessage = "SMA apply failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "SMA",
                    message: self.smaMessage
                )
            }
        }
    }

    func scanI2CBus() {
        guard !i2cOperationInProgress, !timeReferenceSessionInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            i2cOperationMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.capabilityNames.contains("I2C") == true else {
            i2cScanResults = []
            i2cOperationMessage = "I2C is not advertised by this driver."
            return
        }

        i2cOperationInProgress = true
        i2cTransfer = nil
        i2cOperationMessage = "Scanning I2C addresses 0x08 through 0x77..."
        appendSessionLog(
            severity: .info,
            category: "I2C",
            message: i2cOperationMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<[TimeCardI2CProbeResult], Error>.success(
                        try TimeCardClient.scanI2CBus(for: descriptor)
                    )
                } catch {
                    return Result<[TimeCardI2CProbeResult], Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.i2cOperationInProgress = false
            switch result {
            case .success(let results):
                self.i2cScanResults = results
                let present = results.filter(\.isPresent)
                if present.isEmpty {
                    self.i2cOperationMessage = "I2C scan completed: no devices responded."
                } else {
                    let addresses = present
                        .map(\.addressText)
                        .joined(separator: ", ")
                    self.i2cOperationMessage =
                        "I2C scan completed: \(present.count) device(s) responded at \(addresses)."
                }
                self.appendSessionLog(
                    severity: present.isEmpty ? .warning : .success,
                    category: "I2C",
                    message: self.i2cOperationMessage
                )
                self.refresh()
            case .failure(let error):
                self.i2cOperationMessage =
                    "I2C scan failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "I2C",
                    message: self.i2cOperationMessage
                )
            }
        }
    }

    func setI2CMux(channelMask: UInt32) {
        guard !i2cOperationInProgress, !timeReferenceSessionInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            i2cOperationMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.capabilityNames.contains("I2C") == true else {
            i2cOperationMessage = "I2C is not advertised by this driver."
            return
        }

        i2cOperationInProgress = true
        i2cOperationMessage = String(
            format: "Setting I2C mux channel mask to 0x%02x...",
            channelMask & 0xff
        )
        appendSessionLog(
            severity: .info,
            category: "I2C",
            message: i2cOperationMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardI2CMuxSnapshot, Error>.success(
                        try TimeCardClient.setI2CMux(
                            for: descriptor,
                            channelMask: channelMask
                        )
                    )
                } catch {
                    return Result<TimeCardI2CMuxSnapshot, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.i2cOperationInProgress = false
            switch result {
            case .success(let mux):
                self.i2cMux = mux
                self.i2cScanResults.removeAll(keepingCapacity: true)
                self.i2cTransfer = nil
                self.i2cOperationMessage = String(
                    format: "I2C mux set and verified at 0x%02x.",
                    mux.channelMask & 0xff
                )
                self.appendSessionLog(
                    severity: .success,
                    category: "I2C",
                    message: self.i2cOperationMessage
                )
                self.refresh()
            case .failure(let error):
                self.i2cOperationMessage =
                    "I2C mux set failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "I2C",
                    message: self.i2cOperationMessage
                )
            }
        }
    }

    func setLED(
        led: TimeCardLEDKind,
        red: UInt32,
        green: UInt32,
        blue: UInt32,
        globalCurrent: UInt32
    ) {
        guard !automaticLEDEnabled, !i2cOperationInProgress, !timeReferenceSessionInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            i2cOperationMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.capabilityNames.contains("LEDs") == true else {
            i2cOperationMessage = "LED control is not advertised by this driver."
            return
        }

        i2cOperationInProgress = true
        i2cOperationMessage = "Setting \(led.label) LED..."
        appendSessionLog(
            severity: .info,
            category: "LED",
            message: i2cOperationMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardLEDState, Error>.success(
                        try TimeCardClient.setLEDState(
                            for: descriptor,
                            led: led,
                            red: red,
                            green: green,
                            blue: blue,
                            globalCurrent: globalCurrent
                        )
                    )
                } catch {
                    return Result<TimeCardLEDState, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.i2cOperationInProgress = false
            switch result {
            case .success(let state):
                self.mergeLEDStates([state])
                self.i2cOperationMessage =
                    "\(state.led.label) LED set and verified at RGB \(state.rgbText)."
                self.appendSessionLog(
                    severity: .success,
                    category: "LED",
                    message: self.i2cOperationMessage
                )
                self.refresh()
            case .failure(let error):
                self.i2cOperationMessage =
                    "\(led.label) LED set failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "LED",
                    message: self.i2cOperationMessage
                )
            }
        }
    }

    func applyGNSSLEDPolicy() {
        applyLEDPolicy(
            label: "GNSS LED policy",
            includeGNSS: true,
            includeSMA: false
        )
    }

    func applySMALEDPolicy() {
        applyLEDPolicy(
            label: "SMA LED policy",
            includeGNSS: false,
            includeSMA: true
        )
    }

    func applyAllLEDPolicy() {
        applyLEDPolicy(
            label: "GNSS and SMA LED policy",
            includeGNSS: true,
            includeSMA: true
        )
    }

    func runReadOnlySelfTest() {
        guard !motionIOInProgress, !timeReferenceSessionInProgress, !selfTestInProgress, !profileOperationInProgress, !peripheralOperationInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            selfTestMessage = "No Time Card is selected."
            selfTestReport = TimeCardSelfTestReport(
                runAt: Date(),
                items: [
                    TimeCardSelfTestItem(
                        "Driver service",
                        severity: serviceDetected ? .warning : .waiting,
                        detail: serviceDetected
                            ? "A service was seen earlier, but it is not selected."
                            : "No Time Card DriverKit service has been discovered."
                    ),
                    TimeCardSelfTestItem(
                        "User-client access",
                        severity: .waiting,
                        detail: "Select or discover a Time Card before running the self-test."
                    ),
                ]
            )
            return
        }

        selfTestInProgress = true
        selfTestMessage = "Running read-only production self-test..."
        appendSessionLog(
            severity: .info,
            category: "Self-test",
            message: selfTestMessage
        )

        Task { [weak self] in
            let outcome = await Task.detached(
                priority: .userInitiated
            ) { () -> TimeCardSelfTestOutcome in
                do {
                    let currentSnapshot = try TimeCardClient.readSnapshot(
                        for: descriptor
                    )
                    var sensors: TimeCardSensorSnapshot?
                    var sensorError: String?
                    var routes: [TimeCardSMARoute] = []
                    var smaError: String?
                    var i2cStatus: TimeCardI2CStatusSnapshot?
                    var i2cMux: TimeCardI2CMuxSnapshot?
                    var ledStates: [TimeCardLEDState] = []
                    var i2cErrors: [String] = []
                    var uartObservation: TimeCardUARTObservation?
                    var uartError: String?

                    if currentSnapshot.capabilityNames.contains("SMA") {
                        do {
                            routes = try TimeCardClient.querySMARoutes(
                                for: descriptor
                            )
                        } catch {
                            smaError = error.localizedDescription
                        }
                    }

                    if currentSnapshot.capabilityNames.contains("Sensors") {
                        do {
                            sensors = try TimeCardClient.querySensors(
                                for: descriptor
                            )
                        } catch {
                            sensorError = error.localizedDescription
                        }
                    }

                    if currentSnapshot.capabilityNames.contains("I2C") {
                        do {
                            i2cStatus = try TimeCardClient.queryI2CStatus(
                                for: descriptor
                            )
                            i2cMux = try TimeCardClient.queryI2CMux(
                                for: descriptor
                            )
                        } catch {
                            i2cErrors.append(error.localizedDescription)
                        }
                    }

                    if currentSnapshot.capabilityNames.contains("LEDs") {
                        do {
                            ledStates = try TimeCardClient.queryLEDStates(
                                for: descriptor
                            )
                        } catch {
                            i2cErrors.append(error.localizedDescription)
                        }
                    }

                    if currentSnapshot.supportsUART {
                        do {
                            uartObservation = try TimeCardClient.observeUART(
                                for: descriptor,
                                port: .gnss,
                                timeoutMilliseconds: 100
                            )
                        } catch {
                            uartError = error.localizedDescription
                        }
                    }

                    let i2cError = i2cErrors.isEmpty
                        ? nil : i2cErrors.joined(separator: "; ")
                    let baseReport = TimeCardMonitor.buildSelfTestReport(
                        snapshot: currentSnapshot,
                        sensors: sensors,
                        sensorError: sensorError,
                        routes: routes,
                        smaError: smaError,
                        i2cStatus: i2cStatus,
                        i2cMux: i2cMux,
                        ledStates: ledStates,
                        i2cError: i2cError,
                        uartObservation: uartObservation,
                        uartError: uartError
                    )
                    var timingChecks: [TimeCardSelfTestItem] = []
                    if currentSnapshot.supportsClockSource {
                        do {
                            let clock = try TimeCardClient.queryClockControl(for: descriptor)
                            timingChecks.append(.init("Clock-source API", severity: .pass,
                                detail: "Configured \(TimeCardClockControlState.name(clock.source)); active \(TimeCardClockControlState.name(clock.activeSource)); \(clock.availableSources.count) supported selections. Read-only check; no setter called."))
                        } catch {
                            timingChecks.append(.init("Clock-source API", severity: .fail, detail: error.localizedDescription))
                        }
                    } else {
                        timingChecks.append(.init("Clock-source API", severity: .gated,
                            detail: "Requires ABI v10 and a supported clock-core contract."))
                    }
                    if currentSnapshot.supportsFrequency {
                        do {
                            let counters = try TimeCardClient.queryFrequencies(for: descriptor)
                            let issues = counters.contains { $0.hasError || $0.hasOverrun }
                            timingChecks.append(.init("Frequency-counter API", severity: issues ? .warning : .pass,
                                detail: "\(counters.count) channels read; \(counters.filter { $0.measurementHz != nil }.count) valid measurements. No configuration changed."))
                        } catch {
                            timingChecks.append(.init("Frequency-counter API", severity: .fail, detail: error.localizedDescription))
                        }
                    } else {
                        timingChecks.append(.init("Frequency-counter API", severity: .gated,
                            detail: "Counter presence is not verified for this image. No optional timing addresses were probed."))
                    }
                    if currentSnapshot.supportsPTMQuery {
                        do {
                            let pair = try TimeCardClient.queryPTM(for: descriptor)
                            timingChecks.append(.init("PCIe PTM", severity: .pass,
                                detail: "Round trip \(pair.roundTripNS) ns, responder \(pair.responderNS) ns. Root time is unqualified."))
                        } catch { timingChecks.append(.init("PCIe PTM", severity: .gated, detail: error.localizedDescription)) }
                    }
                    if currentSnapshot.supportsPPS {
                        for core in currentSnapshot.ppsCores {
                            do {
                                let engine = try TimeCardClient.queryPPS(for: descriptor, core: core)
                                timingChecks.append(.init(engine.title,
                                    severity: engine.validFields == 0 ? .gated : (engine.errors.isEmpty ? .pass : .warning),
                                    detail: "Core \(engine.versionText); valid fields \(engine.validFields); \(engine.enabled ? "enabled" : "disabled"). " +
                                        (engine.validFields == 0 ? "Only version read; register contract unrecognized." : engine.errors.joined(separator: "; ")) +
                                        " No PPS settings changed."))
                            } catch { timingChecks.append(.init("PPS engine \(core)", severity: .fail, detail: error.localizedDescription)) }
                        }
                    } else {
                        timingChecks.append(.init("PPS engines", severity: .gated, detail: "Requires ABI v12 and a supported Meta, Celestica, WiWi or ADVA X1/X2 register map."))
                    }
                    let report = TimeCardSelfTestReport(runAt: baseReport.runAt, items: baseReport.items + timingChecks)
                    return .success(
                        snapshot: currentSnapshot,
                        sensors: sensors,
                        sensorError: sensorError,
                        routes: routes,
                        smaError: smaError,
                        i2cStatus: i2cStatus,
                        i2cMux: i2cMux,
                        ledStates: ledStates,
                        i2cError: i2cError,
                        uartObservation: uartObservation,
                        uartError: uartError,
                        report: report
                    )
                } catch {
                    let report = TimeCardMonitor.buildFailedSelfTestReport(
                        error: error
                    )
                    return .failure(
                        report: report,
                        message: "Self-test failed: \(error.localizedDescription)"
                    )
                }
            }.value

            guard let self else { return }
            self.selfTestInProgress = false
            self.applySelfTestOutcome(outcome)
        }
    }

    private func applyLEDPolicy(
        label: String,
        includeGNSS: Bool,
        includeSMA: Bool
    ) {
        guard !automaticLEDEnabled, !i2cOperationInProgress, !timeReferenceSessionInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            i2cOperationMessage = "No Time Card is selected."
            return
        }
        guard let currentSnapshot = snapshot else {
            i2cOperationMessage = "No Time Card status snapshot is available."
            return
        }
        guard currentSnapshot.capabilityNames.contains("LEDs") else {
            i2cOperationMessage = "LED control is not advertised by this driver."
            return
        }
        if includeSMA && !currentSnapshot.capabilityNames.contains("SMA") {
            i2cOperationMessage = "SMA routing is not advertised by this driver."
            return
        }

        i2cOperationInProgress = true
        i2cOperationMessage = "Applying \(label)..."
        appendSessionLog(
            severity: .info,
            category: "LED",
            message: i2cOperationMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> Result<TimeCardLEDPolicyResult, Error> in
                do {
                    var states: [TimeCardLEDState] = []
                    var routes: [TimeCardSMARoute] = []

                    if includeGNSS {
                        for plan in TimeCardLEDPolicy.gnssPlans(
                            for: currentSnapshot
                        ) {
                            if let state = try TimeCardMonitor.applyLEDPlan(
                                plan,
                                descriptor: descriptor
                            ) {
                                states.append(state)
                            }
                        }
                    }

                    if includeSMA {
                        routes = try TimeCardClient.querySMARoutes(
                            for: descriptor
                        )
                        for route in routes where route.isPresent {
                            guard let plan = TimeCardLEDPolicy.smaPlan(
                                for: route
                            ) else {
                                continue
                            }
                            if let state = try TimeCardMonitor.applyLEDPlan(
                                plan,
                                descriptor: descriptor
                            ) {
                                states.append(state)
                            }
                        }
                    }

                    return .success(
                        TimeCardLEDPolicyResult(
                            states: states,
                            routes: routes
                        )
                    )
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.i2cOperationInProgress = false
            switch result {
            case .success(let policyResult):
                self.mergeLEDStates(policyResult.states)
                if !policyResult.routes.isEmpty {
                    self.smaRoutes = policyResult.routes
                }
                self.i2cOperationMessage =
                    "\(label) applied to \(policyResult.states.count) LED(s)."
                self.appendSessionLog(
                    severity: .success,
                    category: "LED",
                    message: self.i2cOperationMessage
                )
                self.refresh()
            case .failure(let error):
                self.i2cOperationMessage =
                    "\(label) failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "LED",
                    message: self.i2cOperationMessage
                )
            }
        }
    }

    private func applySelfTestOutcome(_ outcome: TimeCardSelfTestOutcome) {
        switch outcome {
        case .success(
            let currentSnapshot, let sensors, let sensorError, let routes,
            let smaError, let currentI2CStatus, let currentI2CMux,
            let currentLEDStates, let i2cError, let currentUARTObservation,
            let uartError, let report
        ):
            snapshot = currentSnapshot
            state = .connected
            errorMessage = ""
            recoverySuggestion = ""
            lastUpdated = Date()
            appendSamplingWindow(currentSnapshot.sampleWindowNanoseconds)
            if !routes.isEmpty {
                smaRoutes = routes
            }
            if let smaError {
                smaMessage = "SMA self-test failed: \(smaError)"
            } else if !routes.isEmpty {
                smaMessage = "SMA connector states refreshed by self-test."
            } else if currentSnapshot.capabilityNames.contains("SMA") {
                smaMessage = "SMA self-test returned no connector routes."
            } else {
                smaMessage = "SMA routing is not advertised by this profile."
            }
            sensorTelemetry = sensors
            if let sensors {
                sensorMessage = sensors.validReadings.isEmpty
                    ? "Sensor self-test returned no valid samples."
                    : "\(sensors.validReadings.count) live sensor block(s)."
                appendSensorHistory(sensors)
            } else if let sensorError {
                sensorMessage = "Sensor self-test failed: \(sensorError)"
            } else if currentSnapshot.capabilityNames.contains("Sensors") {
                sensorMessage = "Sensor branch is advertised but no sample was returned."
            } else {
                sensorMessage = "Sensor branch is not advertised by this profile."
                sensorHistory.removeAll(keepingCapacity: true)
            }
            i2cStatus = currentI2CStatus
            i2cMux = currentI2CMux
            ledStates = currentLEDStates
            if let i2cError {
                i2cMessage = "I2C/LED self-test issue: \(i2cError)"
            } else if currentI2CStatus != nil || currentI2CMux != nil ||
                !currentLEDStates.isEmpty {
                let fitted = currentLEDStates.filter(\.isPresent).count
                i2cMessage =
                    "I2C/LED self-test refreshed, \(fitted)/\(currentLEDStates.count) LED state(s) live."
            } else if currentSnapshot.capabilityNames.contains("I2C") ||
                currentSnapshot.capabilityNames.contains("LEDs") {
                i2cMessage = "I2C or LED capability is advertised but returned no sample."
            } else {
                i2cMessage = "I2C and LED control are not advertised by this profile."
            }
            uartObservation = currentUARTObservation
            if let currentUARTObservation {
                uartMessage = "UART self-test: \(currentUARTObservation.summary)."
            } else if let uartError {
                uartMessage = "UART self-test failed: \(uartError)"
            } else if currentSnapshot.supportsUART {
                uartMessage = "Hardware UART is advertised but no observation was returned."
            } else {
                uartReadResult = nil
                uartWriteResult = nil
                uartMessage = currentSnapshot.abiVersion >= 8
                    ? "Hardware UART is not advertised by this profile."
                    : "Hardware UART requires DriverKit ABI v8."
            }
            selfTestReport = report
            selfTestMessage = "Self-test complete: \(report.summary)."
            appendSessionLog(
                severity: report.attentionCount == 0 ? .success : .warning,
                category: "Self-test",
                message: selfTestMessage
            )

        case .failure(let report, let message):
            selfTestReport = report
            selfTestMessage = message
            appendSessionLog(
                severity: .error,
                category: "Self-test",
                message: message
            )
        }
    }

    private func mergeLEDStates(_ updates: [TimeCardLEDState]) {
        var states = ledStates
        for update in updates {
            if let index = states.firstIndex(where: { $0.led == update.led }) {
                states[index] = update
            } else {
                states.append(update)
            }
        }
        states.sort { $0.led.rawValue < $1.led.rawValue }
        ledStates = states
    }


    nonisolated private static func applyLEDPlan(
        _ plan: TimeCardLEDPlan,
        descriptor: TimeCardServiceDescriptor
    ) throws -> TimeCardLEDState? {
        do {
            return try TimeCardClient.setLEDState(
                for: descriptor,
                led: plan.led,
                red: plan.red,
                green: plan.green,
                blue: plan.blue,
                globalCurrent: plan.globalCurrent
            )
        } catch TimeCardClientError.methodFailed(let selector, let result)
            where plan.optional && selector == 7 &&
                result == kIOReturnUnsupported {
            return nil
        }
    }

    nonisolated private static func buildSelfTestReport(
        snapshot: TimeCardDeviceSnapshot,
        sensors: TimeCardSensorSnapshot?,
        sensorError: String?,
        routes: [TimeCardSMARoute],
        smaError: String?,
        i2cStatus: TimeCardI2CStatusSnapshot?,
        i2cMux: TimeCardI2CMuxSnapshot?,
        ledStates: [TimeCardLEDState],
        i2cError: String?,
        uartObservation: TimeCardUARTObservation?,
        uartError: String?
    ) -> TimeCardSelfTestReport {
        var items: [TimeCardSelfTestItem] = [
            TimeCardSelfTestItem(
                "Driver service",
                severity: .pass,
                detail: "A Time Card DriverKit service is selected."
            ),
            TimeCardSelfTestItem(
                "User-client access",
                severity: .pass,
                detail: "The app opened the DriverKit user client successfully."
            ),
            TimeCardSelfTestItem(
                "Board profile",
                severity: snapshot.boardProfile >= 1 &&
                    snapshot.boardProfile <= 6 ? .pass : .warning,
                detail: "\(snapshot.boardName), PCI \(snapshot.pciIdentity), \(snapshot.layoutName) register map."
            ),
            TimeCardSelfTestItem(
                "Clock read and cross-timestamp",
                severity: snapshot.sampleWindowNanoseconds > 0 ? .pass : .warning,
                detail: "Sampling window \(snapshot.sampleWindowNanoseconds) ns, source \(snapshot.configuredClockSource ?? 0)."
            ),
            TimeCardSelfTestItem(
                "Driver capability contract",
                severity: snapshot.abiVersion >= 7 ? .pass : .warning,
                detail: "ABI v\(snapshot.abiVersion), capabilities \(snapshot.capabilityNames.joined(separator: ", "))."
            ),
        ]

        if snapshot.capabilityNames.contains("ToD") {
            items.append(
                TimeCardSelfTestItem(
                    "ToD and GNSS summary",
                    severity: snapshot.todTelemetryAvailable ||
                        snapshot.gnssTelemetryAvailable ? .pass : .gated,
                    detail: snapshot.todTelemetryAvailable ||
                        snapshot.gnssTelemetryAvailable
                        ? "Optional UTC, leap, GNSS, or satellite summary registers are exposed."
                        : "This FPGA image exposes ToD status but not optional UTC/GNSS summary registers."
                )
            )
        } else {
            items.append(
                TimeCardSelfTestItem(
                    "ToD and GNSS summary",
                    severity: .gated,
                    detail: "The selected board profile does not advertise ToD telemetry."
                )
            )
        }

        if snapshot.capabilityNames.contains("SMA") {
            if let smaError {
                items.append(
                    TimeCardSelfTestItem(
                        "SMA routing",
                        severity: .fail,
                        detail: smaError
                    )
                )
            } else {
                let present = routes.filter(\.isPresent).count
                items.append(
                    TimeCardSelfTestItem(
                        "SMA routing",
                        severity: present == 4 ? .pass : .warning,
                        detail: "\(present)/4 connector route(s) returned live readback."
                    )
                )
            }
        } else {
            items.append(
                TimeCardSelfTestItem(
                    "SMA routing",
                    severity: .gated,
                    detail: "SMA routing is not advertised by this profile."
                )
            )
        }

        if snapshot.capabilityNames.contains("Sensors") {
            if let sensorError {
                items.append(
                    TimeCardSelfTestItem(
                        "Sensor fabric",
                        severity: .fail,
                        detail: sensorError
                    )
                )
            } else if let sensors {
                let valid = sensors.validReadings.count
                let severity: TimeCardSelfTestSeverity =
                    valid > 0 && sensors.muxWasRestored ? .pass : .warning
                items.append(
                    TimeCardSelfTestItem(
                        "Sensor fabric",
                        severity: severity,
                        detail: "\(valid)/\(sensors.readings.count) valid block(s), mux restored \(sensors.muxWasRestored ? "yes" : "no")."
                    )
                )
            } else {
                items.append(
                    TimeCardSelfTestItem(
                        "Sensor fabric",
                        severity: .warning,
                        detail: "Sensors are advertised but no sample was returned."
                    )
                )
            }
        } else {
            items.append(
                TimeCardSelfTestItem(
                    "Sensor fabric",
                    severity: .gated,
                    detail: "Sensors are not advertised by this profile."
                )
            )
        }

        if snapshot.capabilityNames.contains("I2C") {
            if let i2cError {
                items.append(
                    TimeCardSelfTestItem(
                        "I2C controller",
                        severity: .fail,
                        detail: i2cError
                    )
                )
            } else if let i2cStatus {
                let knownDevices = i2cStatus.knownDeviceNames.isEmpty
                    ? "none" : i2cStatus.knownDeviceNames.joined(separator: ", ")
                let severity: TimeCardSelfTestSeverity =
                    i2cStatus.isPresent &&
                    !i2cStatus.isBusBusy ? .pass : .warning
                items.append(
                    TimeCardSelfTestItem(
                        "I2C controller",
                        severity: severity,
                        detail: "Status 0x\(String(format: "%02x", i2cStatus.status & 0xff)), idle between transactions, known devices \(knownDevices)."
                    )
                )
            } else {
                items.append(
                    TimeCardSelfTestItem(
                        "I2C controller",
                        severity: .warning,
                        detail: "I2C is advertised but controller status was not returned."
                    )
                )
            }

            if let i2cMux {
                items.append(
                    TimeCardSelfTestItem(
                        "I2C mux",
                        severity: i2cMux.isPresent ? .pass : .warning,
                        detail: String(
                            format: "Mux %@, channel mask 0x%02x.",
                            i2cMux.isPresent ? "present" : "not present",
                            i2cMux.channelMask & 0xff
                        )
                    )
                )
            } else {
                items.append(
                    TimeCardSelfTestItem(
                        "I2C mux",
                        severity: .warning,
                        detail: "I2C mux readback was not returned."
                    )
                )
            }
        } else {
            items.append(
                TimeCardSelfTestItem(
                    "I2C controller",
                    severity: .gated,
                    detail: "I2C is not advertised by this profile."
                )
            )
            items.append(
                TimeCardSelfTestItem(
                    "I2C mux",
                    severity: .gated,
                    detail: "Mux control depends on the I2C controller ABI."
                )
            )
        }

        if snapshot.capabilityNames.contains("LEDs") {
            if let i2cError {
                items.append(
                    TimeCardSelfTestItem(
                        "LED controller",
                        severity: .fail,
                        detail: i2cError
                    )
                )
            } else {
                let present = ledStates.filter(\.isPresent).count
                items.append(
                    TimeCardSelfTestItem(
                        "LED controller",
                        severity: present > 0 ? .pass : .warning,
                        detail: "\(present)/\(ledStates.count) subsystem LED state(s) returned readback."
                    )
                )
            }
        } else {
            items.append(
                TimeCardSelfTestItem(
                    "LED controller",
                    severity: .gated,
                    detail: "LED control is not advertised by this profile."
                )
            )
        }

        if snapshot.supportsUART {
            if let uartError {
                items.append(
                    TimeCardSelfTestItem(
                        "Hardware UART stream",
                        severity: .fail,
                        detail: uartError
                    )
                )
            } else if let uartObservation {
                items.append(
                    TimeCardSelfTestItem(
                        "Hardware UART stream",
                        severity: uartObservation.isPresent ? .pass : .warning,
                        detail: "\(uartObservation.summary), non-draining observe path."
                    )
                )
            } else {
                items.append(
                    TimeCardSelfTestItem(
                        "Hardware UART stream",
                        severity: .warning,
                        detail: "UART is advertised but the observe check returned no sample."
                    )
                )
            }
        } else {
            items.append(
                TimeCardSelfTestItem(
                    "Hardware UART stream",
                    severity: .gated,
                    detail: snapshot.abiVersion >= 8
                        ? "UART is not advertised by this board profile."
                        : "DriverKit ABI v8 is required for hardware UART access."
                )
            )
        }

        return TimeCardSelfTestReport(runAt: Date(), items: items)
    }

    nonisolated private static func buildFailedSelfTestReport(
        error: Error
    ) -> TimeCardSelfTestReport {
        TimeCardSelfTestReport(
            runAt: Date(),
            items: [
                TimeCardSelfTestItem(
                    "Driver service",
                    severity: .warning,
                    detail: "A selected service was available before the self-test started."
                ),
                TimeCardSelfTestItem(
                    "User-client access",
                    severity: .fail,
                    detail: error.localizedDescription
                ),
                TimeCardSelfTestItem(
                    "Clock read and cross-timestamp",
                    severity: .fail,
                    detail: "The status snapshot could not be read."
                ),
            ]
        )
    }

    func readI2C(
        address: UInt32,
        subaddress: UInt32,
        subaddressLength: UInt32,
        length: UInt32
    ) {
        guard !i2cOperationInProgress, !timeReferenceSessionInProgress else { return }
        guard let descriptor = selectedDescriptor else {
            i2cOperationMessage = "No Time Card is selected."
            return
        }
        guard snapshot?.capabilityNames.contains("I2C") == true else {
            i2cOperationMessage = "I2C is not advertised by this driver."
            return
        }

        i2cOperationInProgress = true
        i2cOperationMessage = String(
            format: "Reading %u byte(s) from I2C 0x%02x...",
            length,
            address & 0xff
        )
        appendSessionLog(
            severity: .info,
            category: "I2C",
            message: i2cOperationMessage
        )

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return Result<TimeCardI2CTransferSnapshot, Error>.success(
                        try TimeCardClient.readI2C(
                            for: descriptor,
                            address: address,
                            subaddress: subaddress,
                            subaddressLength: subaddressLength,
                            length: length
                        )
                    )
                } catch {
                    return Result<TimeCardI2CTransferSnapshot, Error>.failure(error)
                }
            }.value

            guard let self else { return }
            self.i2cOperationInProgress = false
            switch result {
            case .success(let transfer):
                self.i2cTransfer = transfer
                self.i2cOperationMessage = String(
                    format: "Read %u byte(s) from %@, controller 0x%02x.",
                    transfer.length,
                    transfer.addressText,
                    transfer.controllerStatus & 0xff
                )
                self.appendSessionLog(
                    severity: .success,
                    category: "I2C",
                    message: self.i2cOperationMessage
                )
                self.refresh()
            case .failure(let error):
                self.i2cOperationMessage =
                    "I2C read failed: \(error.localizedDescription)"
                self.appendSessionLog(
                    severity: .error,
                    category: "I2C",
                    message: self.i2cOperationMessage
                )
            }
        }
    }

    func setAutomaticLEDEnabled(_ enabled: Bool) {
        guard !automaticLEDBusy else { return }
        automaticLEDEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: AutomaticLEDPolicyState.preferenceKey)
        automaticLEDState.reset()
        automaticLEDMessage = enabled
            ? "Waiting to initialize the connected card's LEDs."
            : "Manual mode. Existing LED colors are retained."
        appendSessionLog(severity: .info, category: "LED", message: enabled
            ? "Automatic startup and status LEDs enabled."
            : "Automatic LEDs disabled; manual controls are available.")
        refresh()
    }

    private func refreshAutomaticLEDs() {
        guard !externalIOBusy else {
            automaticLEDMessage = "Another Time Card process owns I/O. Automatic LEDs resume after its session ends."
            return
        }
        guard automaticLEDEnabled else {
            automaticLEDMessage = "Manual mode. Existing LED colors are retained."
            return
        }
        guard state == .connected, let descriptor = selectedDescriptor, let snapshot else {
            automaticLEDMessage = "Waiting for a connected Time Card."
            return
        }
        guard snapshot.capabilityNames.contains("LEDs") else {
            automaticLEDMessage = "Automatic LEDs are unavailable for this driver or board profile."
            return
        }
        let busy = refreshInProgress || commandInProgress || profileOperationInProgress ||
            peripheralOperationInProgress || selfTestInProgress || i2cOperationInProgress ||
            timeReferenceSessionInProgress || nativeSerialSessionInProgress ||
            uartCaptureInProgress || uartOperationInProgress || serialCaptureInProgress ||
            timingRefreshInProgress
        if timeReferenceSessionInProgress || nativeSerialSessionInProgress || uartCaptureInProgress {
            automaticLEDMessage = "Deferred during serial reception. Existing colors are retained; updates resume after the session stops."
        } else if busy && !automaticLEDBusy {
            automaticLEDMessage = "Waiting for the current card operation to finish."
        }
        guard automaticLEDState.mayAttempt(enabled: true, ready: true, busy: busy,
                                           at: ProcessInfo.processInfo.systemUptime),
              beginPeripheralOperation() else { return }
        // Reserve the shared I/O path before spawning work. Receiver startup and
        // manual writes cannot interleave with a slow LED-controller transaction.
        i2cOperationInProgress = true
        automaticLEDBusy = true
        let initialize = !automaticLEDState.initialized
        automaticLEDState.begin(at: ProcessInfo.processInfo.systemUptime)
        automaticLEDMessage = initialize ? "Initializing startup LEDs..." : "Checking LED status..."
        let generation = selectionGeneration

        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                () -> Result<(TimeCardLEDPolicyResult, Int), Error> in
                do {
                    let current = try TimeCardClient.readSnapshot(for: descriptor)
                    guard current.capabilityNames.contains("LEDs") else {
                        throw TimeCardClientError.methodFailed(selector: 7, result: kIOReturnUnsupported)
                    }
                    let routes = current.capabilityNames.contains("SMA")
                        ? try TimeCardClient.querySMARoutes(for: descriptor) : []
                    var states = try TimeCardClient.queryLEDStates(for: descriptor)
                    let plans = TimeCardLEDPolicy.gnssPlans(for: current) +
                        routes.filter(\.isPresent).compactMap { TimeCardLEDPolicy.smaPlan(for: $0) }
                    let changes = TimeCardLEDPolicy.changes(plans, from: states, initialize: initialize)
                    var written = 0
                    for plan in changes {
                        if let verified = try TimeCardMonitor.applyLEDPlan(plan, descriptor: descriptor) {
                            guard plan.matches(verified) else {
                                throw NSError(domain: "TimeCardLEDPolicy", code: 1, userInfo: [
                                    NSLocalizedDescriptionKey: "\(plan.led.label) LED readback did not match the requested color."
                                ])
                            }
                            states.removeAll { $0.led == verified.led }
                            states.append(verified)
                            written += 1
                        }
                    }
                    return .success((TimeCardLEDPolicyResult(states: states, routes: routes), written))
                } catch { return .failure(error) }
            }.value
            guard let self else { return }
            self.automaticLEDBusy = false
            self.i2cOperationInProgress = false
            self.peripheralOperationInProgress = false
            self.commandInProgress = false
            guard generation == self.selectionGeneration else { return }
            switch result {
            case .success(let (policy, written)):
                self.mergeLEDStates(policy.states)
                self.smaRoutes = policy.routes
                self.automaticLEDState.succeeded(at: ProcessInfo.processInfo.systemUptime)
                self.automaticLEDMessage = "Automatic LEDs active. \(policy.states.filter(\.isPresent).count) fitted LEDs verified."
                if written > 0 {
                    self.appendSessionLog(severity: .success, category: "LED",
                        message: "Automatic \(initialize ? "startup" : "status") policy set and verified \(written) LED(s).")
                }
            case .failure(let error):
                self.automaticLEDMessage = "Automatic LED update failed; retrying in 30 seconds. \(error.localizedDescription)"
                self.automaticLEDState.begin(at: ProcessInfo.processInfo.systemUptime)
                self.appendSessionLog(severity: .warning, category: "LED", message: self.automaticLEDMessage)
            }
        }
    }

    private func automaticRefresh() {
        guard Date() >= nextAutomaticAttempt else { return }
        startRefresh(queueIfBusy: false)
    }

    private func performRefresh() {
        startRefresh(queueIfBusy: true)
    }

    private func startRefresh(queueIfBusy: Bool) {
        guard !remoteSuspended, !profileOperationInProgress, !automaticLEDBusy else { return }
        if motionIOInProgress {
            manualRefreshPending = true
            return
        }
        if refreshInProgress {
            if queueIfBusy {
                manualRefreshPending = true
            }
            return
        }

        refreshInProgress = true
        let requestedServiceID = selectedServiceID
        let generation = selectionGeneration
        externalIOBusy = requestedServiceID.map { TimeCardIOLease.externallyBusy(service: $0) } ?? false
        let includePeripherals = !externalIOBusy && !timeReferenceSessionInProgress && !uartCaptureInProgress && !peripheralOperationInProgress

        Task { [weak self] in
            let outcome = await Task.detached(
                priority: .utility
            ) { () -> TimeCardRefreshOutcome in
                do {
                    let discovered = try TimeCardClient.discoverServices()
                    guard !discovered.isEmpty else {
                        return .failure(
                            services: [],
                            selected: nil,
                            error: .serviceNotFound
                        )
                    }

                    let descriptor = discovered.first {
                        $0.id == requestedServiceID
                    } ?? discovered[0]
                    do {
                        let snapshot = try TimeCardClient.readSnapshot(
                            for: descriptor
                        )
                        var sensors: TimeCardSensorSnapshot?
                        var sensorError: String?
                        var i2cStatus: TimeCardI2CStatusSnapshot?
                        var i2cMux: TimeCardI2CMuxSnapshot?
                        var ledStates: [TimeCardLEDState] = []
                        var i2cErrors: [String] = []
                        if includePeripherals && snapshot.capabilityNames.contains("Sensors") {
                            do {
                                sensors = try TimeCardClient.querySensors(
                                    for: descriptor
                                )
                            } catch {
                                sensorError = error.localizedDescription
                            }
                        }
                        if includePeripherals && snapshot.capabilityNames.contains("I2C") {
                            do {
                                i2cStatus = try TimeCardClient.queryI2CStatus(
                                    for: descriptor
                                )
                                i2cMux = try TimeCardClient.queryI2CMux(
                                    for: descriptor
                                )
                            } catch {
                                i2cErrors.append(error.localizedDescription)
                            }
                        }
                        if includePeripherals && snapshot.capabilityNames.contains("LEDs") {
                            do {
                                ledStates = try TimeCardClient.queryLEDStates(
                                    for: descriptor
                                )
                            } catch {
                                i2cErrors.append(error.localizedDescription)
                            }
                        }
                        return .success(
                            services: discovered,
                            selected: descriptor,
                            snapshot: snapshot,
                            sensors: sensors,
                            sensorError: sensorError,
                            i2cStatus: i2cStatus,
                            i2cMux: i2cMux,
                            ledStates: ledStates,
                            i2cError: i2cErrors.isEmpty
                                ? nil : i2cErrors.joined(separator: "; ")
                        )
                    } catch let error as TimeCardClientError {
                        return .failure(
                            services: discovered,
                            selected: descriptor,
                            error: error
                        )
                    }
                } catch let error as TimeCardClientError {
                    return .failure(
                        services: [], selected: nil, error: error
                    )
                } catch {
                    return .unexpected(error.localizedDescription)
                }
            }.value

            guard let self else { return }
            self.finishRefresh(outcome, generation: generation)
        }
    }

    private func finishRefresh(
        _ outcome: TimeCardRefreshOutcome,
        generation: UInt64
    ) {
        refreshInProgress = false
        if generation == selectionGeneration {
            apply(outcome)
            refreshAutomaticLEDs()
        }

        if manualRefreshPending {
            manualRefreshPending = false
            refresh()
        }
    }

    private func apply(_ outcome: TimeCardRefreshOutcome) {
        switch outcome {
        case .success(
            let discovered, let selected, let current, let sensors,
            let sensorError, let currentI2CStatus, let currentI2CMux,
            let currentLEDStates, let i2cError
        ):
            services = discovered
            updateSelectedService(selected)
            snapshot = current
            state = .connected
            errorMessage = ""
            recoverySuggestion = ""
            lastUpdated = Date()
            appendSamplingWindow(current.sampleWindowNanoseconds)
            appendTelemetry(current, sensors: sensors)
            logRefreshStateIfNeeded(current)
            sensorTelemetry = sensors
            if let sensors {
                sensorMessage = sensors.validReadings.isEmpty
                    ? "Sensor branch responded, but no valid samples were returned."
                    : "\(sensors.validReadings.count) live sensor block(s)."
                appendSensorHistory(sensors)
            } else if let sensorError {
                sensorMessage = "Sensor refresh failed: \(sensorError)"
            } else if current.capabilityNames.contains("Sensors") {
                sensorMessage = "Sensor branch is advertised but has not sampled yet."
            } else {
                sensorMessage = "Sensor branch is not advertised by this profile."
                sensorHistory.removeAll(keepingCapacity: true)
            }
            i2cStatus = currentI2CStatus
            i2cMux = currentI2CMux
            ledStates = currentLEDStates
            if current.supportsUART && uartMessage.isEmpty {
                uartMessage = "Hardware UART stream ABI is available."
            } else if !current.supportsUART {
                uartObservation = nil
                uartReadResult = nil
                uartWriteResult = nil
                uartMessage = current.abiVersion >= 8
                    ? "Hardware UART is not advertised by this profile."
                    : "Hardware UART requires DriverKit ABI v8."
            }
            var i2cMessages: [String] = []
            if let currentI2CStatus {
                let devices = currentI2CStatus.knownDeviceNames.isEmpty
                    ? "no known devices"
                    : currentI2CStatus.knownDeviceNames.joined(separator: ", ")
                i2cMessages.append("I2C controller refreshed, \(devices)")
            }
            if let currentI2CMux {
                let muxState = currentI2CMux.isPresent ? "live" : "not present"
                i2cMessages.append(
                    String(
                        format: "mux %@ at 0x%02x",
                        muxState,
                        currentI2CMux.channelMask & 0xff
                    )
                )
            }
            if !currentLEDStates.isEmpty {
                let fitted = currentLEDStates.filter(\.isPresent).count
                i2cMessages.append(
                    "\(fitted)/\(currentLEDStates.count) LED state(s) live"
                )
            }
            if let i2cError {
                i2cMessages.append("partial refresh issue: \(i2cError)")
            }
            if !i2cMessages.isEmpty {
                i2cMessage = i2cMessages.joined(separator: "; ") + "."
            } else if let i2cError {
                i2cMessage = "I2C/LED refresh failed: \(i2cError)"
            } else if current.capabilityNames.contains("I2C") ||
                current.capabilityNames.contains("LEDs") {
                i2cMessage = "I2C or LED capability is advertised but has not sampled yet."
            } else {
                i2cMessage = "I2C and LED control are not advertised by this profile."
                ledStates.removeAll(keepingCapacity: true)
            }
            if current.capabilityNames.contains("SMA") && smaRoutes.isEmpty {
                refreshSMA()
            }
            nextAutomaticAttempt = .distantPast

        case .failure(let discovered, let selected, let error):
            automaticLEDState.reset()
            services = discovered
            updateSelectedService(selected)
            snapshot = nil
            sensorTelemetry = nil
            i2cStatus = nil
            i2cMux = nil
            ledStates.removeAll(keepingCapacity: true)
            i2cScanResults.removeAll(keepingCapacity: true)
            i2cTransfer = nil
            uartObservation = nil
            uartReadResult = nil
            uartMessage = ""
            errorMessage = error.localizedDescription
            recoverySuggestion = error.recoverySuggestion ?? ""
            switch error {
            case .serviceNotFound, .serviceDisappeared:
                state = .noService
                nextAutomaticAttempt = Date().addingTimeInterval(2)
            case .openFailed(let result)
                where result == kIOReturnNotPrivileged
                    || result == kIOReturnNotPermitted:
                state = .accessUnavailable
                nextAutomaticAttempt = Date().addingTimeInterval(30)
            default:
                state = .failed
                nextAutomaticAttempt = Date().addingTimeInterval(5)
            }
            logRefreshFailureIfNeeded(error.localizedDescription)

        case .unexpected(let message):
            automaticLEDState.reset()
            snapshot = nil
            sensorTelemetry = nil
            i2cStatus = nil
            i2cMux = nil
            ledStates.removeAll(keepingCapacity: true)
            i2cScanResults.removeAll(keepingCapacity: true)
            i2cTransfer = nil
            uartObservation = nil
            uartReadResult = nil
            uartMessage = ""
            state = .failed
            errorMessage = message
            recoverySuggestion = ""
            nextAutomaticAttempt = Date().addingTimeInterval(5)
            logRefreshFailureIfNeeded(message)
        }
    }

    private func updateSelectedService(
        _ descriptor: TimeCardServiceDescriptor?
    ) {
        let newServiceID = descriptor?.id
        if selectedServiceID != newServiceID {
            selectionGeneration &+= 1
            automaticLEDState.reset()
            clearTimingState()
            stopTelemetryRecording(reason: "Time Card disconnected or selection changed")
            telemetryHistory.removeAll(keepingCapacity: true)
            selectedServiceID = newServiceID
            samplingWindowHistory.removeAll(keepingCapacity: true)
            sensorHistory.removeAll(keepingCapacity: true)
            i2cScanResults.removeAll(keepingCapacity: true)
            i2cTransfer = nil
            uartObservation = nil
            uartReadResult = nil
            uartMessage = ""
        }
    }

    private func logRefreshStateIfNeeded(_ snapshot: TimeCardDeviceSnapshot) {
        let syncState = monitorSyncStatus(snapshot)
        if lastLoggedServiceID != selectedServiceID {
            lastLoggedServiceID = selectedServiceID
            appendSessionLog(
                severity: .success,
                category: "Driver",
                message: "Connected to \(snapshot.boardName), PCI \(snapshot.pciIdentity), ABI \(snapshot.abiVersion)."
            )
        }
        if syncState != lastLoggedSyncState {
            lastLoggedSyncState = syncState
            appendSessionLog(
                severity: syncState == "In sync" ? .success : .warning,
                category: "Clock",
                message: "Clock state is \(syncState), source \(monitorClockSource(snapshot))."
            )
        }
        lastLoggedFailure = ""
    }

    private func monitorSyncStatus(_ snapshot: TimeCardDeviceSnapshot) -> String {
        guard let inSync = snapshot.clockInSync else { return "Unavailable" }
        return inSync ? "In sync" : "Not in sync"
    }

    private func monitorClockSource(_ snapshot: TimeCardDeviceSnapshot) -> String {
        guard let source = snapshot.configuredClockSource else {
            return "Unavailable"
        }
        return String(format: "0x%02x", source)
    }

    private func logRefreshFailureIfNeeded(_ message: String) {
        guard message != lastLoggedFailure else { return }
        lastLoggedFailure = message
        appendSessionLog(
            severity: .error,
            category: "Driver",
            message: message
        )
    }

    private func appendSessionLog(
        severity: TimeCardSessionLogSeverity,
        category: String,
        message: String
    ) {
        sessionLog.append(
            TimeCardSessionLogEntry(
                timestamp: Date(),
                severity: severity,
                category: category,
                message: message
            )
        )
        if sessionLog.count > sessionLogCapacity {
            sessionLog.removeFirst(sessionLog.count - sessionLogCapacity)
        }
    }

    private var selectedDescriptor: TimeCardServiceDescriptor? {
        guard !remoteSuspended, let selectedServiceID else { return nil }
        return services.first { $0.id == selectedServiceID }
    }

    var serviceDetected: Bool {
        !services.isEmpty
    }

    private func appendSamplingWindow(_ nanoseconds: UInt64) {
        samplingWindowHistory.append(
            SamplingWindowPoint(
                timestamp: Date(), nanoseconds: Double(nanoseconds)
            )
        )
        if samplingWindowHistory.count > historyCapacity {
            samplingWindowHistory.removeFirst(
                samplingWindowHistory.count - historyCapacity
            )
        }
    }

    private func appendSensorHistory(_ telemetry: TimeCardSensorSnapshot) {
        let timestamp = Date()
        for reading in telemetry.readings where reading.isValid {
            guard let temperature = reading.temperatureCelsius else {
                continue
            }
            let series = "\(reading.kind.label) 0x" +
                String(format: "%02x", reading.address)
            sensorHistory.append(
                SensorHistoryPoint(
                    timestamp: timestamp,
                    series: series,
                    value: temperature
                )
            )
        }
        if sensorHistory.count > historyCapacity * 5 {
            sensorHistory.removeFirst(
                sensorHistory.count - historyCapacity * 5
            )
        }
    }
}
