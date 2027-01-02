import Foundation
#if os(iOS)
import UIKit
#endif

// Device operations are the reviewed Time Stick entry points. Do not forward selectors or raw USB calls.
@MainActor final class StudioStickDriver {
    private let diagnostics = InterfaceDiagnostics()
    private let midiTelemetry = TimeStickMIDIReceiver()
    private let firmwareCrypto = TimeStickFirmwareCrypto()
    private let ramFirmwareCrypto = TimeStickRAMReleaseTrust()
    private let factoryInstaller = TimeStickFactoryInstaller()
    private let signedUpdateLock = NSLock()
    private var signedUpdate: (token: String, transfer: String, update: TimeStickSignedUpdate)?
    @MainActor private var clockBridge: TimeStickClockSession?
    @MainActor private var directTiming: TimeStickTimingCoordinator?
    @MainActor private var directRunActivity: TimeStickRunActivity?
    // Version of the embedded updater, independent of the enclosing Studio release.
    static let clientVersion = "1.1.17"
    private var foreground: Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .active
        #else
        return true
        #endif
    }
    private func argument<T>(_ args: [Any], _ index: Int) throws -> T {
        guard let value = args[index] as? T else { throw TimeStickClockError("Invalid Time Stick argument.") }
        return value
    }
    func call(_ method: String, _ args: [Any]) async throws -> Any {
        guard foreground else { throw TimeStickClockError("Return to Time Stick before using hardware.") }
        switch method {
        case "factorySetupDevices" where args.count == 0: return try await factorySetupDevices()
        case "factorySetupStatus" where args.count == 0: return factorySetupStatus()
        case "factorySetupInstall" where args.count == 1: return try await factorySetupInstall(id: try argument(args, 0))
        #if os(macOS)
        case "startupSetup" where args.count == 4: return try await startupSetup(serial: try argument(args, 0), mac: try argument(args, 1), action: try argument(args, 2), attempt: try argument(args, 3))
        #endif
        #if os(macOS)
        case "includedFirmwarePackage" where args.count == 0: return try includedFirmwarePackage()
        #endif
        #if os(macOS)
        case "verifyIncludedFirmwareSignature" where args.count == 2: return try verifyIncludedFirmwareSignature(message: try argument(args, 0), signature: try argument(args, 1))
        #endif
        #if os(macOS)
        case "includedFirmwareExchange" where args.count == 6: return try await includedFirmwareExchange(serial: try argument(args, 0), mac: try argument(args, 1), operation: try argument(args, 2), request: try argument(args, 3), transfer: try argument(args, 4), body: try argument(args, 5))
        #endif
        case "prepareSignedFirmwareUpdate" where args.count == 4: return try await prepareSignedFirmwareUpdate(serial: try argument(args, 0), mac: try argument(args, 1), transfer: try argument(args, 2), base64: try argument(args, 3))
        case "signedFirmwareExchange" where args.count == 5: return try await signedFirmwareExchange(token: try argument(args, 0), operation: try argument(args, 1), request: try argument(args, 2), transfer: try argument(args, 3), body: try argument(args, 4))
        case "firmwareTrustedKeys" where args.count == 0: return firmwareTrustedKeys()
        case "firmwareVerifySignature" where args.count == 1: return firmwareVerifySignature(options: try argument(args, 0))
        case "firmwareSHA256" where args.count == 1: return try firmwareSHA256(options: try argument(args, 0))
        case "firmwareFetch" where args.count == 1: return try await firmwareFetch(options: try argument(args, 0))
        case "clockBridgeStatus" where args.count == 0: return await clockBridgeStatus()
        case "clockBridgeStart" where args.count == 1: return try await clockBridgeStart(direction: try argument(args, 0))
        case "clockBridgeStop" where args.count == 0: return await clockBridgeStop()
        case "clockPulseStart" where args.count == 1: return try await clockPulseStart(options: try argument(args, 0))
        case "clockPulsePreview" where args.count == 1: try await clockPulsePreview(options: try argument(args, 0)); return NSNull()
        case "clockPulseStop" where args.count == 0: return await clockPulseStop()
        case "midiCommand" where args.count == 1: return try await midiCommand(operation: try argument(args, 0))
        case "midiConfigureServo" where args.count == 1: return try await midiConfigureServo(options: try argument(args, 0))
        case "midiDomain" where args.count == 1: return try await midiDomain(domain: try argument(args, 0))
        case "midiRate" where args.count == 1: return try await midiRate(hz: try argument(args, 0))
        case "midiSelectRole" where args.count == 1: return try await midiSelectRole(role: try argument(args, 0))
        case "midiGNSSCommand" where args.count == 1: return try await midiGNSSCommand(options: try argument(args, 0))
        case "ramFirmwareInspect" where args.count == 1: return try ramFirmwareInspect(json: try argument(args, 0))
        case "ramFirmwareLoad" where args.count == 2: return try await ramFirmwareLoad(id: try argument(args, 0), json: try argument(args, 1))
        case "ramFirmwareStatus" where args.count == 0: return ramFirmwareStatus()
        case "ramFirmwareLoadForDevice" where args.count == 3: return try await ramFirmwareLoadForDevice(id: try argument(args, 0), json: try argument(args, 1), target: try argument(args, 2))
        case "ramFirmwareTrustedKeys" where args.count == 0: return ramFirmwareTrustedKeys()
        case "ramFirmwareVerifySignature" where args.count == 1: return ramFirmwareVerifySignature(options: try argument(args, 0))
        case "ramFirmwareInfo" where args.count == 1: return try await ramFirmwareInfo(id: try argument(args, 0))
        case "ramFirmwareCancel" where args.count == 0: await ramFirmwareCancel(); return NSNull()
        case "firmwareRecoveryImages" where args.count == 0: return firmwareRecoveryImages()
        case "firmwareTransferID" where args.count == 0: return firmwareTransferID()
        case "midiFirmwareExchange" where args.count == 4: return try await midiFirmwareExchange(operation: try argument(args, 0), request: try argument(args, 1), transfer: try argument(args, 2), body: try argument(args, 3))
        case "midiFirmwareInfo" where args.count == 0: return try await midiFirmwareInfo()
        case "midiSources" where args.count == 0: return try await midiSources()
        case "midiConnect" where args.count == 1: try await midiConnect(id: try argument(args, 0)); return NSNull()
        case "midiStatus" where args.count == 0: return await midiStatus()
        case "midiSavedRuns" where args.count == 0: return try midiSavedRuns()
        case "midiReadRun" where args.count == 1: return try midiReadRun(id: try argument(args, 0))
        case "midiExportRun" where args.count == 0: return try midiExportRun()
        case "midiDisconnect" where args.count == 0: await midiDisconnect(); return NSNull()
        case "midiSelectBootTiming" where args.count == 2: try await midiSelectBootTiming(deviceMAC: try argument(args, 0), serial: try argument(args, 1)); return NSNull()
        case "ethernetFirstReset" where args.count == 1: try await ethernetFirstReset(options: try argument(args, 0)); return NSNull()
        case "ethernetFirstTargets" where args.count == 0: return try await ethernetFirstTargets()
        case "ethernetBootstrapDevices" where args.count == 0: return try await ethernetBootstrapDevices()
        case "ethernetForwardingCheck" where args.count == 1: return try await ethernetForwardingCheck(options: try argument(args, 0))
        case "ethernetEnterBootstrap" where args.count == 1: return try await ethernetEnterBootstrap(options: try argument(args, 0))
        case "ncmConnect" where args.count == 1: return try await ncmConnect(options: try argument(args, 0))
        case "ncmCommand" where args.count == 1: return try await ncmCommand(operation: try argument(args, 0))
        case "ncmStatus" where args.count == 0: return await ncmStatus()
        case "ncmDisconnect" where args.count == 0: await ncmDisconnect(); return NSNull()
        case "ncmExportRun" where args.count == 0: return try await ncmExportRun()
        case "snapshot" where args.count == 0: return try snapshot()
        default: throw TimeStickClockError("Unsupported Time Stick operation.")
        }
    }
    func shutdown() async {
        factoryInstaller.cancel()
        midiTelemetry.cancelRAMLoad()
        clockBridge?.interrupt("Time Stick workspace suspended.")
        midiTelemetry.noteBackgroundInterruption()
        directRunActivity?.end()
        await directTiming?.closeAll()
        directRunActivity?.end()
        signedUpdateLock.withLock { signedUpdate = nil }
    }

    private func factorySetupDevices() async throws -> [String: Any] {
            try await self.factoryInstaller.devices()
    }
    private func factorySetupStatus() -> [String: Any] { self.factoryInstaller.snapshot() }
    private func factorySetupInstall(id: String) async throws -> [String: Any] {
            try await self.timingCoordinator().withFirmwarePreparation { validate in
                try validate()
                return try await self.factoryInstaller.install(id: id)
            }
    }
        #if os(macOS)
    private func startupSetup(serial: String, mac: String, action: String, attempt: String) async throws -> [String: Any] {
            if action == "receipt" {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: false)
                return try EthernetStartup.receipt(serial: serial, mac: mac, attempt: attempt, base: base)
            }
            if action == "check" {
                _ = try await EthernetStartup.download()
                return ["serial":serial, "mac":mac, "state":"startup-ready", "busy":false,
                        "attempt":attempt, "companionSHA256":EthernetStartup.digest, "progress":100, "message":"Verified Ethernet startup."]
            }
            try TSFactoryBytes.require(action == "install", "Invalid startup command.")
            return try await self.timingCoordinator().withFirmwarePreparation { validate in
                try validate()
                return try await self.factoryInstaller.install(id: "", startup: (serial, mac, attempt))
            }
    }
        #endif
        #if os(macOS)
    private func includedFirmwarePackage() throws -> String {
            try TimeStickFactoryAssets.bundledUpdate.get().container.base64EncodedString()
    }
        #endif
        #if os(macOS)
    private func verifyIncludedFirmwareSignature(message: String, signature: String) throws -> Bool {
            let assets = try TimeStickFactoryAssets.bundledUpdate.get()
            return Data(base64Encoded: message) == TimeStickFirmwareCrypto.domain + assets.auth.prefix(assets.manifestBytes) &&
                   Data(base64Encoded: signature) == assets.auth.suffix(384)
    }
        #endif
        #if os(macOS)
    private func includedFirmwareExchange(serial: String, mac: String, operation: Int, request: Int, transfer: String, body: String) async throws -> String {
            let assets = try TimeStickFactoryAssets.bundledUpdate.get()
            let value = try await self.timingCoordinator().performMIDI {
                ["body": try await self.midiTelemetry.firmwareExchange(operation: operation, requestID: request, transfer: transfer, bodyBase64: body) { info, op, bytes in
                    assets.permitsUpdate(info, serial: serial, mac: mac, operation: op, body: bytes)
                }]
            }
            return value["body"] as? String ?? ""
    }
        #endif
    private func prepareSignedFirmwareUpdate(serial: String, mac: String, transfer: String, base64: String) async throws -> [String: Any] {
            guard UUID(uuidString: transfer) != nil,
                  base64.utf8.count <= ((TimeStickSignedUpdate.maximumBytes + 2) / 3) * 4,
                  let bytes = Data(base64Encoded: base64), bytes.base64EncodedString() == base64 else {
                throw TimeStickFactoryError("Invalid signed firmware package.")
            }
            return try await self.timingCoordinator().performMIDI {
                let reply = try await self.midiTelemetry.firmwareInfo()
                guard let device = reply["device"] as? [String: Any], device["serial"] as? String == serial, device["mac"] as? String == mac else {
                    throw TimeStickFactoryError("The selected Time Stick changed. Check firmware status again.")
                }
                let update = try TimeStickSignedUpdate(container: bytes, device: device,
                    appVersion: Self.clientVersion)
                let token = UUID().uuidString.lowercased()
                self.signedUpdateLock.withLock { self.signedUpdate = (token, transfer, update) }
                return ["token": token, "serial": serial, "mac": mac, "packageSHA256": update.packageSHA256,
                        "recoveryImageSHA256": update.recoveryHash]
            }
    }
    private func signedFirmwareExchange(token: String, operation: Int, request: Int, transfer: String, body: String) async throws -> String {
            guard let authorized = self.signedUpdateLock.withLock({ self.signedUpdate }), authorized.token == token, authorized.transfer == transfer else {
                throw TimeStickFactoryError("Verify the signed update for this device again before continuing.")
            }
            let result = try await self.timingCoordinator().performMIDI {
                ["body": try await self.midiTelemetry.firmwareExchange(operation: operation, requestID: request, transfer: transfer, bodyBase64: body) { info, op, bytes in
                    authorized.update.permits(info, operation: op, body: bytes)
                }]
            }
            return result["body"] as? String ?? ""
    }
    private func firmwareTrustedKeys() -> [[String: Any]] { self.firmwareCrypto.trustedKeys() }
    private func firmwareVerifySignature(options: [String: String]) -> Bool {
            self.firmwareCrypto.verify(keyId: options["keyId"] ?? "", algorithm: options["algorithm"] ?? "",
                messageBase64: options["messageBase64"] ?? "", signatureBase64: options["signatureBase64"] ?? "")
    }
    private func firmwareSHA256(options: [String: String]) throws -> String {
            try self.firmwareCrypto.sha256(bytesBase64: options["bytesBase64"] ?? "")
    }
    private func firmwareFetch(options: [String: String]) async throws -> [String: Any] {
            try await TimeStickFirmwareDownload().fetch(url: options["url"] ?? "", kind: options["kind"] ?? "")
    }
    private func clockBridgeStatus() async -> [String: Any] {
            await self.clockCoordinator().snapshot()
    }
    private func clockBridgeStart(direction: String) async throws -> [String: Any] {
            try await self.timingCoordinator().performMIDI { try self.clockCoordinator().start(direction: direction) }
    }
    private func clockBridgeStop() async -> [String: Any] {
            await self.clockCoordinator().stop()
    }
    private func clockPulseStart(options: [String: Any]) async throws -> [String: Any] {
            try await self.timingCoordinator().performMIDI { try await self.clockCoordinator().startPulses(options) }
    }
    private func clockPulsePreview(options: [String: Any]) async throws {
            try await self.previewClockPulse(options)
    }
    private func clockPulseStop() async -> [String: Any] {
            await self.clockCoordinator().stopPulses()
    }
    private func midiCommand(operation: Int) async throws -> [String: Any] {
            try await self.timingCoordinator().performMIDI {
                if operation == 3 { _ = await self.clockBridge?.stop() }
                else { try self.clockBridge?.requireHardwareAvailable() }
                return try await self.midiTelemetry.command(operation: operation)
            }
    }
    private func midiConfigureServo(options: [String:Any]) async throws -> [String:Any] {
            try await self.timingCoordinator().performMIDI {try self.clockBridge?.requireHardwareAvailable(); return try await self.midiTelemetry.configureAppServo(options)}
    }
    private func midiDomain(domain: Int) async throws -> [String:Any] {
            try await self.timingCoordinator().performMIDI {try self.clockBridge?.requireHardwareAvailable(); return try await self.midiTelemetry.domain(domain)}
    }
    private func midiRate(hz: Int) async throws -> [String:Any] {
            try await self.timingCoordinator().performMIDI {try self.clockBridge?.requireHardwareAvailable(); return try await self.midiTelemetry.rate(hz)}
    }
    private func midiSelectRole(role: String) async throws -> [String: Any] {
            try await self.timingCoordinator().performMIDI { try self.clockBridge?.requireHardwareAvailable(); return try await self.midiTelemetry.selectRole(role) }
    }
    private func midiGNSSCommand(options: [String: Any]) async throws -> [String: Any] {
            try await self.timingCoordinator().performMIDI {
                try self.clockBridge?.requireHardwareAvailable()
                return try await self.midiTelemetry.gnssCommand(operation: options["operation"] as? String ?? "", baudRate: TimeStickGNSSOptions.integer(options["baudRate"]), options: options)
            }
    }
    private func ramFirmwareInspect(json: String) throws -> [String:Any] {
            try self.ramFirmwareCrypto.prepare(json,appVersion:Self.clientVersion).summary
    }
    private func ramFirmwareLoad(id: Int32,json: String) async throws -> [String:Any] {
            // Validate before closing a current session or opening a device.
            let input = try self.ramFirmwareCrypto.prepare(json,appVersion:Self.clientVersion)
            return try await self.timingCoordinator().withFirmwareConnection(id) { try await self.midiTelemetry.loadRAM(input) }
    }
    private func ramFirmwareStatus() -> [String:Any] { self.midiTelemetry.ramStatus() }
    private func ramFirmwareLoadForDevice(id: Int32,json: String,target: [String:String]) async throws -> [String:Any] {
            let expected=try TimeStickRAMExpectedDevice(target)
            let input=try self.ramFirmwareCrypto.prepare(json,appVersion:Self.clientVersion)
            return try await self.timingCoordinator().withFirmwareConnection(id) {try await self.midiTelemetry.loadRAM(input,expected:expected)}
    }
    private func ramFirmwareTrustedKeys() -> [[String:Any]] { self.ramFirmwareCrypto.trustedKeys() }
    private func ramFirmwareVerifySignature(options: [String:String]) -> Bool {
            self.ramFirmwareCrypto.verify(keyId:options["keyId"] ?? "",algorithm:options["algorithm"] ?? "",messageBase64:options["messageBase64"] ?? "",signatureBase64:options["signatureBase64"] ?? "")
    }
    private func ramFirmwareInfo(id: Int32) async throws -> [String:Any] {
            try await self.timingCoordinator().withFirmwareConnection(id) { try await self.midiTelemetry.ramFirmwareInfo() }
    }
    private func ramFirmwareCancel() async {
            await self.timingCoordinator().cancelFirmwareConnection()
            self.midiTelemetry.cancelRAMLoad()
    }
    private func firmwareRecoveryImages() -> [String] { Array(TimeStickFirmwarePolicy.qualifiedRecoveryImages).sorted() }
    private func firmwareTransferID() -> String { UUID().uuidString.lowercased() }
    private func midiFirmwareExchange(operation: Int,request: Int,transfer: String,body: String) async throws -> String {
            let result=try await self.timingCoordinator().performMIDI {
                ["body":try await self.midiTelemetry.firmwareExchange(operation:operation,requestID:request,transfer:transfer,bodyBase64:body)]
            }
            return result["body"] as! String
    }
    private func midiFirmwareInfo() async throws -> [String: Any] {
            try await self.timingCoordinator().performMIDI { try await self.midiTelemetry.firmwareInfo() }
    }
    private func midiSources() async throws -> [[String: Any]] { try await self.midiTelemetry.sources() }
    private func midiConnect(id: Int32) async throws { try await self.timingCoordinator().connectMIDI(id) }
    private func midiStatus() async -> [String: Any] {
            await self.midiStatusWithActivity()
    }
    private func midiSavedRuns() throws -> [[String: Any]] { try self.midiTelemetry.savedRuns() }
    private func midiReadRun(id: String) throws -> [String: Any] { try self.midiTelemetry.savedRun(id:id) }
    private func midiExportRun() throws -> [String: Any] { try self.midiTelemetry.exportRun() }
    private func midiDisconnect() async { await self.timingCoordinator().disconnect(.midi) }
    private func midiSelectBootTiming(deviceMAC: String, serial: String) async throws {
            let mac = deviceMAC.split(separator: ":").compactMap { UInt8($0, radix: 16) }
            _ = try await self.timingCoordinator().performMIDI {
                try await self.midiTelemetry.selectBootTiming(mac: mac, serial: serial)
                return [:]
            }
    }
    private func ethernetFirstReset(options: [String: String]) async throws {
            _ = try await self.timingCoordinator().withFirmwarePreparation { validate in
                let socket = try await TimeStickNCMUDP.open(interface: options["interfaceName"] ?? "", localIPv4: options["localIPv4"] ?? "")
                defer { socket.close() }
                let identity = try await TimeStickEthernetBootstrap.bootIdentity(transport: socket, validate: validate)
                guard identity.serial == options["serial"], identity.mac.map({ String(format: "%02x", $0) }).joined(separator: ":") == options["deviceMAC"] else {
                    throw TimeStickNCMError("The selected Ethernet Time Stick changed.")
                }
                let service = try TimeStickEthernetBootstrap(transport: socket, mac: identity.mac, validate: validate)
                try await service.identify()
                try await service.enterBootstrap()
                return [:]
            }
    }
    private func ethernetFirstTargets() async throws -> [[String: String]] {
            let result = try await self.timingCoordinator().withFirmwarePreparation { validate in
                ["devices":try await self.ethernetBootDevices(ethernetFirst: true, validate: validate)]
            }
            return result["devices"] as? [[String: String]] ?? []
    }
    private func ethernetBootstrapDevices() async throws -> [String: Any] {
            try await self.timingCoordinator().withFirmwarePreparation { validate in
                ["devices":try await self.ethernetBootDevices(ethernetFirst: false, validate: validate)]
            }
    }
    private func ethernetForwardingCheck(options: [String: String]) async throws -> [String: Any] {
            try await self.timingCoordinator().withFirmwarePreparation { validate in
                try await TimeStickEthernetProbe.run(interface:options["interfaceName"] ?? "",localIPv4:options["localIPv4"] ?? "",
                    peerIPv4:options["peerIPv4"] ?? "",expectedMAC:options["deviceMAC"] ?? "",validate:validate)
            }
    }
    private func ethernetEnterBootstrap(options: [String: String]) async throws -> [String: Any] {
            try await self.timingCoordinator().withFirmwarePreparation { validate in
                let socket = try await TimeStickNCMUDP.open(interface: options["interfaceName"] ?? "", localIPv4: options["localIPv4"] ?? "")
                defer { socket.close() }
                let mac = try await TimeStickEthernetBootstrap.deviceMAC(transport: socket, validate: validate)
                let actual = mac.map { String(format: "%02x", $0) }.joined(separator: ":")
                guard actual == options["deviceMAC"] else { throw TimeStickNCMError("The selected Ethernet device changed. No reset was sent.") }
                let service = try TimeStickEthernetBootstrap(transport: socket, mac: mac, validate: validate)
                try await service.identify(); try validate()
                try await service.enterBootstrap()
                return ["activationAcknowledged": true, "deviceMAC": actual, "flashChanged": false]
            }
    }
    private func ncmConnect(options: [String: String]) async throws -> [String: Any] {
            try await self.timingCoordinator().connectNCM(interface: options["interfaceName"] ?? "",
                localIPv4: options["localIPv4"] ?? "", deviceMAC: options["deviceMAC"] ?? "")
    }
    private func ncmCommand(operation: Int) async throws -> [String: Any] {
            try await self.timingCoordinator().commandNCM(operation)
    }
    private func ncmStatus() async -> [String: Any] { await self.timingCoordinator().statusNCM() }
    private func ncmDisconnect() async { await self.timingCoordinator().disconnect(.ncm) }
    private func ncmExportRun() async throws -> [String: Any] { try await self.timingCoordinator().exportNCM() }
    private func snapshot() throws -> [String: Any] { try self.diagnostics.snapshot() }
    @MainActor private func previewClockPulse(_ options: [String: Any]) async throws {
        guard foreground else { throw TimeStickClockError("Open Time Card Studio before testing an output.") }
        try await clockCoordinator().previewPulse(options)
    }
    @MainActor private func clockCoordinator() -> TimeStickClockSession {
        if let clockBridge { return clockBridge }
        let bridge = TimeStickClockSession(receiver: midiTelemetry); clockBridge = bridge; return bridge
    }

    @MainActor private func midiStatusWithActivity() -> [String: Any] {
        midiTelemetry.refreshConnection()
        var status = midiTelemetry.snapshot()
        #if os(iOS)
        status["screenAwake"] = directRunActivity?.isHeld == true && UIApplication.shared.isIdleTimerDisabled
        #endif
        return status
    }

    @MainActor private func timingCoordinator() -> TimeStickTimingCoordinator {
        if let directTiming { return directTiming }
        let receiver = midiTelemetry
        let activity = TimeStickRunActivity()
        directRunActivity = activity
        receiver.runActivityChanged = { [weak self] active in
            if active && self?.foreground == true { activity.begin() }
            else { activity.end() }
        }
        let coordinator = TimeStickTimingCoordinator(
            midiConnect: { try await receiver.connect(id: $0) }, midiClose: { [weak self] in _ = await self?.clockBridge?.stop(); await receiver.closeSession() },
            midiSnapshot: { receiver.snapshot() }, factory: { interface, address, mac in
                let socket = try await TimeStickNCMUDP.open(interface: interface, localIPv4: address)
                do { return try TimeStickNCMClient(transport: socket, expectedMAC: mac) }
                catch { socket.close(); throw error }
            }, foreground: { [weak self] in self?.foreground == true },
            archive: { try await receiver.archiveExternalReport($0) })
        directTiming = coordinator
        return coordinator
    }

    @MainActor private func ethernetBootDevices(ethernetFirst: Bool, validate: @escaping TimeStickTimingCoordinator.FirmwareCheck) async throws -> [[String: String]] {
        let snapshot = try self.diagnostics.snapshot()
        let interfaces = snapshot["interfaces"] as? [[String: Any]] ?? []
        var found = [[String: String]]()
        for item in interfaces {
            try validate()
            guard item["isUp"] as? Bool == true, item["isRunning"] as? Bool == true,
                  !["wifi", "cellular", "vpn", "loopback"].contains(item["type"] as? String ?? ""),
                  let name = item["name"] as? String else { continue }
            for address in (item["addresses"] as? [String] ?? []).filter({ $0.hasPrefix("169.254.") && !$0.contains(":") }) {
                try validate()
                do {
                    let socket = try await TimeStickNCMUDP.open(interface: name, localIPv4: address)
                    defer { socket.close() }
                    let identity = if ethernetFirst {
                        try await TimeStickEthernetBootstrap.bootIdentity(transport: socket, validate: validate)
                    } else {
                        (mac: try await TimeStickEthernetBootstrap.deviceMAC(transport: socket, validate: validate), serial: "")
                    }
                    var device = ["interfaceName": name, "localIPv4": address,
                        "deviceMAC": identity.mac.map { String(format: "%02x", $0) }.joined(separator: ":")]
                    if ethernetFirst { device["serial"] = identity.serial }
                    found.append(device)
                } catch { try validate() }
            }
        }
        return found
    }
}
