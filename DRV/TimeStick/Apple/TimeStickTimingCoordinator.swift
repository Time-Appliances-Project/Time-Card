import Foundation

/// Owns the selected direct timing connection. A late connect cannot survive a workspace close.
@MainActor final class TimeStickTimingCoordinator {
    enum Mode { case midi, ncm, firmware }
    typealias NCMFactory = (String, String, [UInt8]) async throws -> TimeStickNCMClient
    private let midiConnect: (Int32) async throws -> Void
    private let midiClose: () async -> Void
    private let midiSnapshot: () -> [String: Any]
    private let factory: NCMFactory
    private let foreground: () -> Bool
    private let archive: ([String: Any]) async throws -> Void
    private let now: () -> TimeInterval
    private var selected: Mode?, pending: Mode?
    private var revision: UInt64 = 0
    private var switching = false
    private var client: TimeStickNCMClient?
    private var savedCount = 0, checkpointBusy = false
    private var lastSave: TimeInterval = 0
    private var saveError: String?

    init(midiConnect: @escaping (Int32) async throws -> Void,
         midiClose: @escaping () async -> Void, midiSnapshot: @escaping () -> [String: Any],
         factory: @escaping NCMFactory, foreground: @escaping () -> Bool,
         archive: @escaping ([String: Any]) async throws -> Void,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.midiConnect = midiConnect; self.midiClose = midiClose; self.midiSnapshot = midiSnapshot
        self.factory = factory; self.foreground = foreground; self.archive = archive; self.now = now
    }
    func requireMIDI() throws {
        guard selected == .midi, !switching, foreground() else {
            throw TimeStickNCMError("Connect USB MIDI in the active Time Stick workspace first.")
        }
    }
    func performMIDI(_ action: @MainActor () async throws -> [String: Any]) async throws -> [String: Any] {
        try requireMIDI()
        return try await action()
    }
    private func begin(_ mode: Mode) throws -> UInt64 {
        guard !switching, foreground() else { throw TimeStickNCMError("A timing connection is changing or the app is not active.") }
        switching = true; pending = mode; revision &+= 1; return revision
    }
    private func check(_ token: UInt64) throws {
        guard token == revision, foreground(), !Task.isCancelled else { throw TimeStickNCMError("The timing connection was cancelled or its workspace is no longer active.") }
    }
    private func retire() async throws {
        await midiClose()
        await client?.close()
        await checkpoint(force: true)
        let midi = midiSnapshot(), gnss = midi["gnss"] as? [String: Any]
        guard midi["mayOwnActiveRun"] as? Bool != true, gnss?["mayOwnRX"] as? Bool != true,
              client?.mayOwnRun != true else {
            throw TimeStickNCMError("The previous Time Stick session did not confirm Stop. Reconnect the device and reopen Time Card Studio to check fresh idle status before starting another session.")
        }
        selected = nil
    }
    func withFirmwareConnection(_ id: Int32, action: @MainActor () async throws -> [String:Any]) async throws -> [String:Any] {
        let token=try begin(.firmware)
        defer { switching=false;pending=nil }
        try await retire();try check(token)
        do {
            try await midiConnect(id);try check(token)
            let result=try await action()
            await midiClose();selected=nil
            return result
        } catch { await midiClose();selected=nil;throw error }
    }
    typealias FirmwareCheck = @MainActor () throws -> Void
    func withFirmwarePreparation(_ action: @MainActor (@escaping FirmwareCheck) async throws -> [String: Any]) async throws -> [String: Any] {
        let token = try begin(.firmware)
        defer { switching = false; pending = nil }
        try await retire(); try check(token)
        return try await action { try self.check(token) }
    }
    func cancelFirmwareConnection() {
        // Cancellation during an asynchronous close/connect must survive the
        // receiver opening its fresh session and resetting per-session flags.
        if pending == .firmware { revision &+= 1 }
    }
    func connectMIDI(_ id: Int32) async throws {
        let token = try begin(.midi)
        defer { switching = false; pending = nil }
        try await retire(); try check(token)
        do {
            try await midiConnect(id); try check(token); selected = .midi
        } catch { await midiClose(); throw error }
    }
    func connectNCM(interface: String, localIPv4: String, deviceMAC: String) async throws -> [String: Any] {
        let pieces = deviceMAC.split(separator: ":", omittingEmptySubsequences: false)
        let mac = pieces.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard pieces.count == 6, mac.count == 6, mac[0]&1 == 0, mac.contains(where: { $0 != 0 }) else {
            throw TimeStickNCMError("Enter the six-byte physical Time Stick MAC address, not its virtual management MAC.")
        }
        let token = try begin(.ncm)
        defer { switching = false; pending = nil }
        try await retire(); try check(token)
        let next = try await factory(interface, localIPv4, mac)
        do {
            try check(token)
            await next.setForeground(true)
            _ = try await next.identify(); try check(token)
            client = next; selected = .ncm; savedCount = 0; lastSave = 0; saveError = nil
            return next.snapshot()
        } catch { await next.close(); throw error }
    }
    /// Typed cleanup cannot disconnect another transport selected by a later workspace action.
    func disconnect(_ mode: Mode) async {
        guard selected == mode || pending == mode || (mode == .midi && pending == .firmware) else { return }
        revision &+= 1
        if mode == .midi { await midiClose() }
        else { await client?.close(); await checkpoint(force: true) }
        if selected == mode { selected = nil }
    }
    func closeAll() async {
        revision &+= 1
        await midiClose(); await client?.close(); await checkpoint(force: true); selected = nil
    }
    func commandNCM(_ operation: Int) async throws -> [String: Any] {
        guard selected == .ncm, !switching, foreground(), let client else {
            throw TimeStickNCMError("Identify USB Ethernet in the active Time Stick workspace first.")
        }
        let value: [String: Any]
        switch operation {
        case 1: value = try await client.identify()
        case 2: value = try await client.start()
        case 3: value = try await client.stop(); await checkpoint(force: true)
        default: throw TimeStickNCMError("Unsupported timing command.")
        }
        guard let control = value["control"] as? [String: Any] else { throw TimeStickNCMError("No matching timing acknowledgment.") }
        return control
    }
    func statusNCM() async -> [String: Any] {
        await checkpoint(force: false)
        var value = client?.snapshot() ?? ["connected": false, "receiving": false, "frames": 0,
            "records": [], "commandsSupported": false]
        if let saveError { value["saveError"] = saveError }
        return value
    }
    func exportNCM() async throws -> [String: Any] {
        guard let client else { throw TimeStickNCMError("No USB Ethernet timing session has been recorded.") }
        await checkpoint(force: true)
        let data = try JSONSerialization.data(withJSONObject: client.report(), options: [.sortedKeys])
        return ["fileName": "timestick-ethernet-run.json", "json": String(decoding: data, as: UTF8.self)]
    }
    private func checkpoint(force: Bool) async {
        if checkpointBusy && !force { return }
        while checkpointBusy {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now()+0.02) { continuation.resume() }
            }
        }
        guard let client else { return }
        let count = client.snapshot()["uniqueExchanges"] as? Int ?? 0
        guard count > 0, force || count != savedCount && now()-lastSave >= 30 else { return }
        checkpointBusy = true; defer { checkpointBusy = false }
        do { try await archive(client.report()); savedCount = count; lastSave = now(); saveError = nil }
        catch { saveError = "Run report could not be saved: \(error.localizedDescription)" }
    }
}
