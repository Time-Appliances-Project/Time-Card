import Foundation
import Darwin

final class TimeStickFactoryRecord {
    let directory: URL
    private(set) var report: [String: Any]
    var progress: ([String: Any]) -> Void
    init(directory: URL, device: TimeStickFactoryDevice, progress: @escaping ([String: Any]) -> Void) throws {
        self.directory = directory; self.progress = progress
        report = ["state": "preparing", "message": "Preparing Time Stick setup...", "passed": false,
                  "flashWriteAttempts": 0, "acknowledgedFlashWrites": 0, "completionUncertain": false,
                  "efuseWrites": 0, "coldPowerCycleVerified": false, "productionQualified": false,
                  "identityBefore": device.dictionary, "startedAt": ISO8601DateFormatter().string(from: Date()), "progress": 0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try save()
    }
    static func durable(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url); defer { try? file.close() }; try file.synchronize()
        let fd = open(url.deletingLastPathComponent().path, O_RDONLY)
        guard fd >= 0 else { throw TimeStickFactoryError("Could not preserve the setup backup directory.") }
        defer { close(fd) }
        if fsync(fd) != 0 { throw TimeStickFactoryError("Could not flush the setup backup directory.") }
    }
    func save() throws {
        try Self.durable(try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), to: directory.appendingPathComponent("result.json"))
        progress(report)
    }
    func set(_ fields: [String: Any]) throws { report.merge(fields) { _, new in new }; try save() }
    func stage(_ state: String, _ message: String, _ percent: Int) throws {
        try set(["state": state, "message": message, "progress": percent])
    }
    func event(_ name: String, _ fields: [String: Any]) throws {
        let url = directory.appendingPathComponent("events.jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            try Self.durable(Data(), to: url)
        }
        var item = fields; item["event"] = name
        let handle = try FileHandle(forWritingTo: url); defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf: JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]) + Data([10])); try handle.synchronize()
    }
    func beforeMutation(_ name: String, _ address: Int, _ data: Data = Data()) throws {
        try event(name, ["address": address, "sha256": TSFactoryBytes.sha(data)])
        try set(["flashWriteAttempts": (report["flashWriteAttempts"] as! Int) + 1, "completionUncertain": true])
    }
    func verifiedMutation(_ address: Int) throws {
        try event("flash-readback-verified", ["address": address])
        try set(["acknowledgedFlashWrites": (report["acknowledgedFlashWrites"] as! Int) + 1, "completionUncertain": false])
    }
}

/// Finite transaction, shared by the app and the simulated-device checks.
enum TimeStickFactoryTransaction {
    typealias B = TSFactoryBytes
    static func verify(_ port: TimeStickFactoryPort, _ image: Data, _ assets: TimeStickFactoryAssets) throws -> [String: Any] {
        try B.require(port.device.version == assets.release.revision, "The running firmware revision differs from the selected image.")
        let slot = try TimeStickFactoryImage.verifyInstalled(image, assets: assets)
        try B.require(try port.memory(0x1000000, assets.timingCode.count) == assets.timingCode, "The running firmware differs from the installed image.")
        let diagnostic = try port.read(0xed, 0, 0, 48)
        try B.require(diagnostic.count == 48 && B.read(diagnostic, 8, 4) == 0, "The running firmware reports a fault.")
        try port.checkIdentity()
        return ["residentRevision": "01027fb0", "firmwareRevision": assets.release.revision, "confirmedCounter": assets.release.counter,
                "confirmedSlot": slot, "identityVerified": true, "diagnostic": Array(diagnostic)]
    }
    static func run(port: TimeStickFactoryPort, assets: TimeStickFactoryAssets, record: TimeStickFactoryRecord,
                    check: () throws -> Void) throws -> [String: Any] {
        var before = port.device
        port.event = record.event
        defer { port.close() }
        do {
            try check()
            if before.version == "unidentified" {
                try record.stage("identifying", "Checking factory firmware on Time Stick \(before.serial)...", 1)
                try port.identifyFactory(); before = port.device
                try record.set(["identityBefore": before.dictionary])
            }
            if TimeStickFactoryRelease(revision: before.version) != nil {
                try record.stage("verifying", "Checking the running firmware and its confirmed image...", 10)
                let image = try port.readFlash(0, TimeStickFactoryImage.size)
                try check()
                let proof = try verify(port, image, assets)
                try record.set(["state": "complete", "message": "Time Stick \(before.serial): recovery 71 and firmware \(assets.release.rawValue) verified (counter \(assets.release.counter)).",
                                "passed": true, "progress": 100, "verification": proof, "alreadyInstalled": true,
                                "serial": before.serial, "bootVerified": true, "needsReconnect": false])
                return record.report
            }
            try B.require(before.version == "010209a0", "This stick is not running the supported factory firmware. Its data was retained.")
            try record.stage("backup", "Saving this stick's original firmware and identity...", 5)
            let originalConfiguration = try port.configuration()
            try B.require([1, 2].contains(originalConfiguration), "The factory USB configuration is unsupported.")
            let first: Data, second: Data
            do {
                if originalConfiguration == 2 { try port.setConfiguration(1) }
                first = try port.readFlash(0, TimeStickFactoryImage.size); try check()
                second = try port.readFlash(0, TimeStickFactoryImage.size); try port.checkIdentity()
                if originalConfiguration == 2 { try port.setConfiguration(2) }
            } catch {
                // No execution or flash commands have been issued in this stage.
                if originalConfiguration == 2 { try? port.setConfiguration(2) }
                throw error
            }
            try TimeStickFactoryRecord.durable(first, to: record.directory.appendingPathComponent("factory-read1.bin"))
            try TimeStickFactoryRecord.durable(second, to: record.directory.appendingPathComponent("factory-read2.bin"))
            let target = try TimeStickFactoryImage.compose(first, second, assets: assets)
            try TimeStickFactoryRecord.durable(target, to: record.directory.appendingPathComponent("installed-image.bin"))
            try record.set(["backupSHA256": B.sha(first), "targetSHA256": B.sha(target), "backupSaved": true])
            try check(); try record.stage("preparing", "Preparing the stick for installation...", 20)
            try port.enterROM(first); try check(); try port.romGuard()
            try B.require(try port.readFlash(0, TimeStickFactoryImage.size) == first, "Flash changed before installation. No flash writes were sent.")
            var current = first
            let sectors = TimeStickFactoryImage.sectors(first, target)
            for (index, address) in sectors.enumerated() {
                // Cancellation occurs only between complete sectors. Never leave
                // a header half-written solely because the app became inactive.
                try check()
                if address == 0 || address == 4096 {
                    try B.require(try port.readFlash(0, TimeStickFactoryImage.size) == current, "Staging verification failed before boot activation.")
                    if address == 0 { _ = try TimeStickFactoryImage.header(current, at: 4096) }
                }
                let previous = B.slice(current, address..<address + 4096), desired = B.slice(target, address..<address + 4096)
                try B.require(try port.readFlash(address, 4096) == previous, "A flash sector changed before programming.")
                let erased = previous.allSatisfy { $0 == 255 }
                try B.require(erased || address == 0 || address == 4096, "An installation sector is already in use.")
                try record.stage("installing", address == 0 ? "Activating the verified firmware..." : "Installing recovery 71 and firmware \(assets.release.rawValue)...", 25 + 55 * index / sectors.count)
                try port.beginWrites()
                if !erased {
                    try record.beforeMutation("erase-intent", address); try port.erase(address)
                    try B.require(try port.readFlash(address, 4096).allSatisfy { $0 == 255 }, "Flash erase verification failed. No retry was attempted.")
                    try record.verifiedMutation(address)
                }
                let pages = address == 0 || address == 4096 ? Array(stride(from: 256, to: 4096, by: 256)) + [0] : Array(stride(from: 0, to: 4096, by: 256))
                for offset in pages {
                    let page = B.slice(desired, offset..<offset + 256)
                    if page.allSatisfy({ $0 == 255 }) { continue }
                    try B.require(try port.readFlash(address + offset, 256).allSatisfy { $0 == 255 }, "A programming page is not empty.")
                    try record.beforeMutation("page-intent", address + offset, page); try port.program(address + offset, page)
                    try B.require(try port.readFlash(address + offset, 256) == page, "Page verification failed. No retry was attempted.")
                    try record.verifiedMutation(address + offset)
                }
                try port.finishWrites()
                try B.require(try port.readFlash(address, 4096) == desired, "Sector verification failed.")
                B.put(&current, address, desired)
            }
            try B.require(current == target, "The programming plan was incomplete.")
            try record.stage("verifying", "Verifying the complete installation and preserved factory data...", 85)
            let final = try port.readFlash(0, TimeStickFactoryImage.size)
            try B.require(final == target, "Full flash verification failed."); try TimeStickFactoryImage.preserved(first, final)
            try TimeStickFactoryRecord.durable(final, to: record.directory.appendingPathComponent("verified-readback.bin"))
            _ = try TimeStickFactoryImage.verifyInstalled(final, assets: assets)
            try port.checkIdentity()
            // ROM's warm execution path corrupted resident vector 6 on the
            // fresh-unit test. End after verified flash; a physical cold boot
            // starts the installed image without that unsafe handoff.
            try record.set(["state": "awaiting-reconnect", "serial": before.serial,
                "message": "Time Stick \(before.serial): firmware \(assets.release.rawValue) verified on flash. Unplug it from USB for 15 seconds, reconnect it, then choose Verify installed firmware to finish setup.",
                "passed": false, "flashVerified": true, "needsReconnect": true, "bootVerified": false,
                "progress": 95, "identityPreserved": true])
            return record.report
        } catch {
            try? record.set(["state": "stopped", "message": error.localizedDescription, "passed": false, "automaticRetry": false])
            throw error
        }
    }
}

final class TimeStickFactoryInstaller: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.ispcs.timestick.factory")
    private let lock = NSLock()
    private var busy = false, cancelled = false
    private var progress: [String: Any] = ["state": "idle", "message": "", "progress": 0]
    static var available: Bool {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return true
        #else
        return false
        #endif
    }
    func snapshot() -> [String: Any] { lock.lock(); defer { lock.unlock() }; var result = progress; result["busy"] = busy; result["available"] = Self.available; return result }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private func check() throws { lock.lock(); defer { lock.unlock() }; if cancelled { throw TimeStickFactoryError("Setup stopped at a verified sector boundary. The backup is saved on this Mac.") } }
    private func update(_ report: [String: Any]) { lock.lock(); progress = report; lock.unlock() }
    private func begin() throws {
        lock.lock(); defer { lock.unlock() }
        if busy { throw TimeStickFactoryError("Time Stick setup is already running.") }
        busy = true; cancelled = false
    }
    func devices() async throws -> [String: Any] {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    self.lock.lock(); let busy = self.busy; self.lock.unlock()
                    if busy { continuation.resume(returning: ["available": true, "devices": []]); return }
                    continuation.resume(returning: ["available": true, "devices": try TimeStickFactoryUSB.discover().map(\.dictionary)])
                } catch { continuation.resume(throwing: error) }
            }
        }
        #else
        return ["available": false, "devices": [], "reason": "Set up a new Time Stick once with Time Card Studio on a Mac. Then connect it here."]
        #endif
    }
    func install(id: String, startup: (serial: String, mac: String, attempt: String)? = nil) async throws -> [String: Any] {
        #if targetEnvironment(macCatalyst) || os(macOS)
        try begin()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Time Stick firmware installation")
                defer {
                    ProcessInfo.processInfo.endActivity(activity)
                    self.lock.lock(); self.busy = false; self.lock.unlock()
                }
                do {
                    let found = try TimeStickFactoryUSB.discover().filter { d in
                        if let startup { return d.serial == startup.serial }
                        return d.id == id
                    }
                    guard found.count == 1 else { throw TimeStickFactoryError("The selected Time Stick disconnected. Refresh the device list.") }
                    let device = found[0]
                    if let startup {
                        try TSFactoryBytes.require(device.mac == startup.mac && device.version == "01027fb0" &&
                            device.serial.range(of: "^[0-9a-fA-F]{8}$", options: .regularExpression) != nil,
                            "Check the serial, MAC and recovery firmware.")
                    }
                    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    let directory: URL
                    if let startup {
                        directory = try EthernetStartup.folder(startup.attempt, base: base)
                        try TSFactoryBytes.require(!FileManager.default.fileExists(atPath: directory.path),
                            "This installation already has a record. Check its readback before continuing.")
                    } else {
                        directory = base.appendingPathComponent("TimeStickSetup", isDirectory: true)
                            .appendingPathComponent(UUID().uuidString, isDirectory: true)
                    }
                    let record = try TimeStickFactoryRecord(directory: directory, device: device, progress: self.update)
                    if let startup {
                        try record.set(["attempt": startup.attempt])
                        let bundle = try EthernetStartup.fetchOnInstallerQueue()
                        let port = try TimeStickFactoryUSB(selected: device)
                        defer { port.close() }
                        port.event = record.event
                        try self.check()
                        try port.enterStartupROM()
                        try EthernetStartup.install(port, bundle, record, check: self.check, recheck: EthernetStartup.fetchOnInstallerQueue)
                        continuation.resume(returning: record.report)
                        return
                    }
                    let assets = try TimeStickFactoryAssets.load(release: TimeStickFactoryRelease(revision: device.version) ?? .current)
                    let port = try TimeStickFactoryUSB(selected: device)
                    let result = try TimeStickFactoryTransaction.run(port: port, assets: assets, record: record, check: self.check)
                    continuation.resume(returning: result)
                } catch {
                    self.update(["state": "stopped", "message": error.localizedDescription, "progress": 0])
                    continuation.resume(throwing: error)
                }
            }
        }
        #else
        throw TimeStickFactoryError("First-time installation requires Time Card Studio on a Mac.")
        #endif
    }
}
