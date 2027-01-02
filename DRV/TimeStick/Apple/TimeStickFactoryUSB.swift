import Foundation

struct TimeStickFactoryDevice: Equatable {
    let id: String, serial: String, mac: String, version: String
    let location: UInt32
    let configuration: Int
    var dictionary: [String: Any] {
        ["id": id, "serial": serial, "mac": mac, "version": version, "location": location,
         "state": version == "unidentified" ? "needs-identification" : version == "010209a0" ? "factory" : TimeStickFactoryRelease(revision: version) != nil ? "installed" : "unsupported"]
    }
}

protocol TimeStickFactoryPort: AnyObject {
    var device: TimeStickFactoryDevice { get }
    var event: (String, [String: Any]) throws -> Void { get set }
    func close()
    func checkIdentity() throws
    func identifyFactory() throws
    func configuration() throws -> Int
    func setConfiguration(_ value: Int) throws
    func readFlash(_ address: Int, _ count: Int) throws -> Data
    func memory(_ address: Int, _ count: Int) throws -> Data
    func read(_ request: UInt8, _ value: UInt16, _ index: UInt16, _ count: Int) throws -> Data
    func enterROM(_ baseline: Data) throws
    func romGuard() throws
    func beginWrites() throws
    func finishWrites() throws
    func erase(_ address: Int) throws
    func program(_ address: Int, _ data: Data) throws
}

enum TimeStickFactoryDescriptors {
    static func ethernetMACIndex(_ data: Data) throws -> UInt8 {
        try TSFactoryBytes.require(data.count >= 9 && data[0] == 9 && data[1] == 2 && data[5] == 2 &&
            TSFactoryBytes.read(data, 2, 2) == data.count, "Unsupported Ethernet USB configuration.")
        var offset = 0, ncm = false, indices = [UInt8]()
        while offset < data.count {
            let count = Int(data[offset])
            try TSFactoryBytes.require(count >= 2 && offset + count <= data.count, "Malformed USB configuration descriptor.")
            let d = data.subdata(in: offset..<offset + count)
            if d[1] == 4 { ncm = count >= 9 && d[5] == 2 && d[6] == 13 }
            if ncm && count == 13 && d[1] == 0x24 && d[2] == 15 { indices.append(d[3]) }
            offset += count
        }
        try TSFactoryBytes.require(indices.count == 1 && indices[0] > 0, "The Ethernet MAC descriptor is unavailable.")
        return indices[0]
    }
    static func mac(_ data: Data) throws -> Data {
        try TSFactoryBytes.require(data.count == 26 && data[0] == 26 && data[1] == 3, "Invalid Ethernet MAC descriptor.")
        let value = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        try TSFactoryBytes.require(value.count == 12 && value.allSatisfy { $0.isASCII && $0.isHexDigit }, "Invalid Ethernet MAC address.")
        return TSFactoryBytes.hex(value)
    }
}

#if targetEnvironment(macCatalyst) || os(macOS)
import IOKit
import IOKit.usb

/// Uses public IOKit USB device interfaces. No driver detach, seize, helper or shell.
final class TimeStickFactoryUSB: TimeStickFactoryPort {
    typealias B = TSFactoryBytes
    static let romHash = "88a8aa037da6a9ce8478ab31010659d8f0b02f0592081a09a644dfec887e7b7e"
    private var api: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface500>?>?
    private var service: io_service_t = 0
    private var opened = false
    private var serial = "", location: UInt32 = 0
    private(set) var device: TimeStickFactoryDevice
    var event: (String, [String: Any]) throws -> Void = { _, _ in }
    private static func property(_ service: io_service_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    static func entries() throws -> [(UInt64, UInt64)] {
        var iterator: io_iterator_t = 0
        let rc = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator)
        try io(rc, "USB discovery"); defer { IOObjectRelease(iterator) }
        var entries = [(UInt64, UInt64)]()
        while true {
            let service = IOIteratorNext(iterator); if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard (property(service, "idVendor") as? NSNumber)?.intValue == 0xb95,
                  (property(service, "idProduct") as? NSNumber)?.intValue == 0x1790,
                  (property(service, "bcdDevice") as? NSNumber)?.intValue == 0x500,
                  let session = (property(service, "sessionID") as? NSNumber)?.uint64Value else { continue }
            var entry: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &entry) == 0 { entries.append((entry, session)) }
        }
        return entries
    }
    static func discover() throws -> [TimeStickFactoryDevice] {
        var found = [TimeStickFactoryDevice]()
        for (entry, session) in try entries() {
            let port = try TimeStickFactoryUSB(entry: entry, session: session)
            found.append(port.device); port.close()
        }
        return found
    }
    convenience init(selected: TimeStickFactoryDevice) throws {
        let parts = selected.id.split(separator: ":").compactMap { UInt64($0) }
        guard parts.count == 2 else { throw TimeStickFactoryError("The selected USB connection is invalid.") }
        try self.init(entry: parts[0], session: parts[1])
        do { try B.require(device == selected, "The selected stick changed. Refresh the device list.") }
        catch { close(); throw error }
    }
    private init(entry: UInt64, session: UInt64) throws {
        device = TimeStickFactoryDevice(id: "", serial: "", mac: "", version: "", location: 0, configuration: 0)
        do {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(entry))
            try B.require(service != 0 && (Self.property(service, "sessionID") as? NSNumber)?.uint64Value == session,
                          "The Time Stick USB connection changed.")
            guard let serial = Self.property(service, "USB Serial Number") as? String,
                  serial.range(of: "^[A-Za-z0-9._-]{1,31}$", options: .regularExpression) != nil, serial != ".", serial != "..",
                  let location = Self.property(service, "locationID") as? NSNumber else { throw TimeStickFactoryError("The stick has no valid factory identity.") }
            self.serial = serial; self.location = location.uint32Value
            var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
            var score: Int32 = 0
            // UUIDs from Apple's public IOCFPlugIn.h and IOUSBLib.h macros.
            let client = CFUUIDCreateFromString(nil, "9DC7B780-9EC0-11D4-A54F-000A27052861" as CFString)!
            let pluginID = CFUUIDCreateFromString(nil, "C244E858-109C-11D4-91D4-0050E4C6426F" as CFString)!
            let interface = CFUUIDCreateFromString(nil, "A33CF047-4B5B-48E2-B57D-0207FCEAE13B" as CFString)!
            let rc = IOCreatePlugInInterfaceForService(service, client, pluginID, &plugin, &score)
            guard let plugin else { try Self.io(rc, "USB access"); throw TimeStickFactoryError("USB access is unavailable.") }
            defer { _ = plugin.pointee!.pointee.Release(plugin) }
            try Self.io(rc, "USB access")
            var raw: UnsafeMutableRawPointer?
            let query = plugin.pointee!.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(interface), &raw)
            try B.require(query == 0 && raw != nil, "The USB device interface is unavailable.")
            api = raw!.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface500>?.self)
            try Self.io(api!.pointee!.pointee.USBDeviceOpen(api), "Open Time Stick"); opened = true
            var vid: UInt16 = 0, pid: UInt16 = 0, release: UInt16 = 0
            try Self.io(api!.pointee!.pointee.GetDeviceVendor(api, &vid), "Read USB identity")
            try Self.io(api!.pointee!.pointee.GetDeviceProduct(api, &pid), "Read USB identity")
            try Self.io(api!.pointee!.pointee.GetDeviceReleaseNumber(api, &release), "Read USB identity")
            try B.require(vid == 0xb95 && pid == 0x1790 && release == 0x500, "Unsupported USB hardware.")
            let configuration = try configuration()
            // Factory NCM mode stalls vendor requests. Standard descriptors
            // identify it without changing USB configuration during discovery.
            let mac = try configuration == 2 ? ethernetMAC() : read(1, 0x10, 6, 6)
            try B.require(mac.contains { $0 != 0 } && mac[0] & 1 == 0, "Invalid factory MAC address.")
            device = TimeStickFactoryDevice(id: "\(entry):\(session)", serial: serial,
                mac: mac.map { String(format: "%02x", $0) }.joined(separator: ":"), version: try configuration == 2 ? "unidentified" : version(), location: self.location, configuration: configuration)
        } catch { close(); throw error }
    }
    deinit { close() }
    static func io(_ result: IOReturn, _ operation: String) throws {
        if result != 0 { throw TimeStickFactoryError("\(operation) failed (USB \(String(format: "%08x", result))). No command was retried.") }
    }
    func close() {
        if opened, let api { _ = api.pointee!.pointee.USBDeviceClose(api); opened = false }
        if let api { _ = api.pointee!.pointee.Release(api); self.api = nil }
        if service != 0 { IOObjectRelease(service); service = 0 }
    }
    private func transfer(_ type: UInt8, _ request: UInt8, _ value: UInt16, _ index: UInt16, _ bytes: Data, timeout: UInt32 = 1500) throws -> Data {
        try B.require(opened && bytes.count <= 256, "USB connection is not open or request exceeds the page size.")
        var buffer = bytes, req = IOUSBDevRequestTO()
        req.bmRequestType = type; req.bRequest = request; req.wValue = value; req.wIndex = index; req.wLength = UInt16(bytes.count)
        req.noDataTimeout = timeout; req.completionTimeout = timeout
        let rc = buffer.withUnsafeMutableBytes { pointer -> IOReturn in
            req.pData = pointer.baseAddress
            return api!.pointee!.pointee.DeviceRequestTO(api, &req)
        }
        try Self.io(rc, String(format: "USB request %02x/%02x/%04x/%04x", type, request, value, index))
        try B.require(Int(req.wLenDone) == bytes.count, "The USB reply was incomplete. No command was retried.")
        return buffer
    }
    func read(_ request: UInt8, _ value: UInt16, _ index: UInt16, _ count: Int) throws -> Data {
        try transfer(0xc0, request, value, index, Data(repeating: 0, count: count))
    }
    private func write(_ request: UInt8, _ value: UInt16 = 0, _ index: UInt16 = 0, _ data: Data = Data(), timeout: UInt32 = 3000) throws {
        try event("command-intent", ["request": request, "value": value, "index": index, "bytes": data.count, "sha256": B.sha(data)])
        _ = try transfer(0x40, request, value, index, data, timeout: timeout)
        try event("command-acknowledged", ["request": request, "value": value, "index": index])
    }
    func configuration() throws -> Int { Int(try transfer(0x80, 8, 0, 0, Data([0]))[0]) }
    private func descriptor(_ type: UInt8, _ index: UInt8, _ language: UInt16 = 0, _ count: Int) throws -> Data {
        try transfer(0x80, 6, UInt16(type) << 8 | UInt16(index), language, Data(repeating: 0, count: count))
    }
    private func ethernetMAC() throws -> Data {
        let header = try descriptor(2, 1, 0, 9), count = Int(B.read(header, 2, 2))
        try B.require(count >= 9 && count <= 256, "Unsupported Ethernet USB descriptor length.")
        let index = try TimeStickFactoryDescriptors.ethernetMACIndex(descriptor(2, 1, 0, count))
        let languageHeader = try descriptor(3, 0, 0, 2)
        try B.require(languageHeader[0] >= 4 && languageHeader[0] % 2 == 0 && languageHeader[1] == 3, "USB string language is unavailable.")
        let languages = try descriptor(3, 0, 0, Int(languageHeader[0])), language = UInt16(B.read(languages, 2, 2))
        return try TimeStickFactoryDescriptors.mac(descriptor(3, index, language, 26))
    }
    func identifyFactory() throws {
        try B.require(device.version == "unidentified" && configuration() == 2, "The selected Ethernet connection changed.")
        var restoreAttempted = false
        do {
            try setConfiguration(1)
            try checkIdentity()
            let revision = try version()
            try B.require(revision == "010209a0", "This stick is not running the supported factory firmware. No flash writes were sent.")
            restoreAttempted = true; try setConfiguration(2)
            device = TimeStickFactoryDevice(id: device.id, serial: device.serial, mac: device.mac, version: revision,
                location: device.location, configuration: 2)
            try event("factory-identity-verified", device.dictionary)
        } catch {
            if !restoreAttempted {
                do { try setConfiguration(2) }
                catch { throw TimeStickFactoryError("Factory identification stopped and USB configuration restoration could not be confirmed. No flash writes were sent.") }
            }
            throw error
        }
    }
    func setConfiguration(_ value: Int) throws {
        try B.require([0, 1, 2].contains(value), "Unsupported USB configuration.")
        try event("configuration-intent", ["value": value]); _ = try transfer(0, 9, UInt16(value), 0, Data())
        try B.require(try configuration() == value, "USB configuration did not change as expected.")
    }
    private func version() throws -> String {
        var bytes = Data(); for value: UInt16 in [0xfd, 0xfe, 0xff, 0xfc] { bytes += try read(0x2a, value, 1, 1) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    func checkIdentity() throws {
        let mac = try read(1, 0x10, 6, 6).map { String(format: "%02x", $0) }.joined(separator: ":")
        try B.require(mac == device.mac && Self.property(service, "USB Serial Number") as? String == device.serial, "The connected stick's identity changed.")
    }
    func memory(_ address: Int, _ count: Int) throws -> Data {
        var result = Data()
        for a in stride(from: address, to: address + count, by: 256) { result += try read(0x11, UInt16(a & 65535), UInt16(a >> 16), min(256, address + count - a)) }
        return result
    }
    private func reg(_ address: Int) throws -> UInt32 { UInt32(B.read(try memory(address, 4), 0, 4)) }
    private func writeReg(_ address: Int, _ value: UInt32) throws {
        try B.require([0x1071008, 0x10710b4, 0x1074000].contains(address), "Register is outside the setup procedure.")
        var bytes = Data(repeating: 0, count: 4); B.write(&bytes, 0, UInt64(value), 4)
        try write(0x11, UInt16(address & 65535), UInt16(address >> 16), bytes)
        try B.require(try reg(address) == value, "Register readback failed.")
    }
    private func spiIdle() throws {
        let value = try reg(0x1072010)
        try B.require(value != 0xdeadbeef && value != UInt32.max && value & 3 == 0, "Flash access is busy or unavailable.")
    }
    func readFlash(_ address: Int = 0, _ count: Int = TimeStickFactoryImage.size) throws -> Data {
        try B.require(address >= 0 && count > 0 && address + count <= TimeStickFactoryImage.size && address % 256 == 0 && count % 256 == 0, "Invalid flash read range.")
        let revision = try version()
        let timingFirmware = TimeStickFactoryRelease(revision: revision) != nil
        try B.require(timingFirmware || revision == "010209a0" || revision == "01010300", "Unsupported flash-read firmware.")
        var result = Data()
        for a in stride(from: address, to: address + count, by: 256) {
            if !timingFirmware { try spiIdle() }
            result += try read(0x21, UInt16(a >> 16), UInt16(a & 65535), 256)
            if !timingFirmware { try spiIdle() }
        }
        return result
    }
    private func stockGuard(_ selector: UInt32 = 0) throws {
        try checkIdentity()
        try B.require(try configuration() == 0 && version() == "010209a0", "Factory USB state changed.")
        try B.require(try reg(0x10c0000) == 7 && memory(0x1040120, 4) == Data(repeating: 0, count: 4) && reg(0x1074000) == selector && reg(0xcfa1c) & 0x1f0 == 0x10, "Factory clock or policy state is not ready.")
        try B.require(try reg(0x10c8100) == 15 && reg(0x172100) == 0x1000000 && reg(0x172200) == 0x1000000 && reg(0x1072010) == 8, "Factory DMA is not idle.")
        for a in [0x10c8104, 0x10c8108, 0x172390, 0x133810] { try B.require(try reg(a) == 0, "A factory DMA engine is active.") }
    }
    func romGuard() throws { try romGuard(0) }
    private func romGuard(_ selector: UInt32) throws {
        try checkIdentity()
        try B.require(try configuration() == 0 && version() == "01010300", "The stick is not in its supported ROM.")
        try B.require(try reg(0x10c0000) & 3 == 0 && reg(0x1074000) == selector && memory(0x1042520, 4)[1] & 0x34 == 0 && reg(0xf0018) == 0, "ROM policy or CPU state changed.")
        try B.require(try reg(0x10c8100) & 0x02020000 == 0 && reg(0x172100) & 0x1000001 == 0x1000000 && reg(0x172200) == 0x1000000, "ROM DMA is not idle.")
        for a in [0x10c8104, 0x10c8108, 0x172390, 0x133810] { try B.require(try reg(a) == 0, "A ROM DMA engine is active.") }
        try spiIdle()
    }
    private func reconnect(_ version: String) throws {
        let expected = device; close(); let end = Date().addingTimeInterval(35)
        while Date() < end {
            var matches = [TimeStickFactoryUSB]()
            for (entry, session) in try Self.entries() {
                guard let port = try? TimeStickFactoryUSB(entry: entry, session: session) else { continue }
                if port.device.serial == expected.serial && port.device.mac == expected.mac { matches.append(port) } else { port.close() }
            }
            if matches.count == 1, let port = matches.first, port.device.version == version {
                api = port.api; service = port.service; opened = port.opened; device = port.device; serial = port.serial; location = port.location
                port.api = nil; port.service = 0; port.opened = false
                try event("reconnected", device.dictionary); return
            }
            matches.forEach { $0.close() }; Thread.sleep(forTimeInterval: 0.2)
        }
        throw TimeStickFactoryError("The stick did not return with the expected firmware. Its saved backup is retained; no command was repeated.")
    }
    func enterStartupROM() throws {
        try checkIdentity()
        try B.require(try configuration() == 1 && version() == "01027fb0", "Original recovery is required.")
        let integrity = try read(0xeb, 0, 0, 40), state = try read(0xed, 0, 0, 128)
        try B.require(B.read(integrity, 8, 4) == 0 && B.read(state, 16, 4) == 0, "Recovery reported a hardware fault.")
        let original = device.location
        try event("rom-entry-intent", [:])
        do { try write(0xec, 0x524f, 0x4d31) }
        catch { try event("rom-entry-observation", ["message":error.localizedDescription]) }
        try reconnect("01010300")
        try B.require(try device.location == original && B.sha(memory(0x1050000,40960)) == Self.romHash, "USB port or ROM changed.")
        if try configuration() != 0 { try setConfiguration(0) }
        try romGuard(2)
        try B.require(try read(0x2a, 0xfa, 1, 1) == Data([0]) && reg(0x172300) & 3 == 0 && reg(0x17210c) == 0,
                      "Unexpected ROM DMA state.")
        try writeReg(0x1074000, 0)
        try romGuard()
    }
    func enterROM(_ baseline: Data) throws {
        let original = try configuration(); var configured = false, transferred = false, touched = false, selectorAttempted = false
        var saved = [Int: UInt32]()
        try B.require(device.version == "010209a0" && [1, 2].contains(original), "A supported factory stick is required.")
        do {
            configured = true; try setConfiguration(0); try stockGuard()
            let code = try memory(0x1000000, 66816), expected = B.slice(baseline, 0x5000..<0x15500)
            try B.require(code.prefix(0x10350) == expected.prefix(0x10350) && code.suffix(from: 0x104fc) == expected.suffix(from: 0x104fc), "The running factory executable differs from the supported version.")
            try B.require(try B.sha(memory(0x1050000, 40960)) == Self.romHash, "This mask ROM is unsupported.")
            for a in [0x1071008, 0x1071020, 0x10710b4] { saved[a] = try reg(a) }
            try B.require(saved.values.allSatisfy { $0 != 0xdeadbeef && $0 != UInt32.max } && saved[0x1071008]! & 0x80000000 == 0 && saved[0x1071020]! & 0x1000000 == 0, "Factory Ethernet is not stopped.")
            touched = true; try stockGuard(); try writeReg(0x10710b4, saved[0x10710b4]! & ~0x3000000)
            try stockGuard(); try writeReg(0x1071008, saved[0x1071008]! | 0x80000000)
            let ctl = try reg(0x120000)
            try B.require(try reg(0x1071020) == saved[0x1071020] && ctl != 0xdeadbeef && ctl != UInt32.max, "PTP state is unavailable.")
            try stockGuard(); try write(0xe3, 1)
            var heads: [UInt32]?
            for _ in 0..<3 {
                let values = try [reg(0x120000), reg(0x120010), reg(0x120024)]
                try B.require(values.allSatisfy { $0 != 0xdeadbeef && $0 != UInt32.max } && values[0] & 0x4f == 0 && (heads == nil || heads == Array(values.suffix(2))), "PTP DMA did not stop.")
                heads = Array(values.suffix(2)); Thread.sleep(forTimeInterval: 0.02)
            }
            try stockGuard(); selectorAttempted = true; try writeReg(0x1074000, 2); try stockGuard(2)
            // Journal failure must prevent the execution request. A lost USB ACK
            // is reconciled by discovery, never by resending E2.
            try event("rom-entry-intent", [:]); transferred = true
            do { try write(0xe2, timeout: 2000) } catch { try event("rom-entry-observation", ["message": error.localizedDescription]) }
            try reconnect("01010300"); try romGuard(2)
            try B.require(try B.sha(memory(0x1050000, 40960)) == Self.romHash, "ROM verification failed after reconnecting.")
            try writeReg(0x1074000, 0); try romGuard()
        } catch {
            if configured && !transferred {
                try stockGuard(selectorAttempted && (try reg(0x1074000)) == 2 ? 2 : 0)
                if touched {
                    try writeReg(0x1071008, saved[0x1071008]!)
                    try B.require(try reg(0x1071020) == saved[0x1071020], "Ethernet cleanup could not be verified.")
                    try writeReg(0x10710b4, saved[0x10710b4]!)
                }
                if selectorAttempted { try writeReg(0x1074000, 0) }; try setConfiguration(original)
            }
            throw error
        }
    }
    private func status(_ allowed: UInt32 = 0) throws -> UInt32 {
        try spiIdle(); let value = UInt32(B.read(try read(0x2c, 0, 0, 4), 0, 4)); try spiIdle()
        try B.require(value & ~allowed == 0, "Flash status or protection is unsupported."); return value
    }
    private func ready(_ seconds: TimeInterval) throws {
        let end = Date().addingTimeInterval(seconds)
        while try status(3) & 1 != 0 { try B.require(Date() < end, "Flash completion is uncertain. No automatic retry."); Thread.sleep(forTimeInterval: 0.003) }
    }
    private func flashCommand(_ request: UInt8, _ address: Int = 0, _ data: Data = Data(), timeout: UInt32 = 3000) throws {
        try romGuard(); try write(request, UInt16(address >> 16), UInt16(address & 65535), data, timeout: timeout)
    }
    func beginWrites() throws { _ = try status(); try flashCommand(0x22); try B.require(try status(2) == 2, "Flash write-enable failed.") }
    func finishWrites() throws { try flashCommand(0x23); try ready(1); _ = try status() }
    func erase(_ address: Int) throws {
        try B.require(address == 0 || address == 4096, "Only the two boot-header sectors may be erased.")
        try flashCommand(0x28, address, timeout: 5000); try ready(5)
    }
    func program(_ address: Int, _ data: Data) throws {
        try B.require(address % 256 == 0 && data.count == 256, "Invalid flash page.")
        _ = try status(2); try flashCommand(0x24, address, data); try ready(1)
    }
}
#endif
