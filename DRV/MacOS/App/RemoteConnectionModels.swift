/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Darwin

// Never convert remote registry IDs into local TimeCardServiceDescriptor values.
// The wire representation preserves identifiers and PHC seconds as strings.
enum RemoteJSON: Codable, Hashable, Sendable {
    case object([String: RemoteJSON]), array([RemoteJSON]), string(String)
    case integer(Int64), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([RemoteJSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: RemoteJSON].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    subscript(_ key: String) -> RemoteJSON { fields[key] ?? .null }
    var fields: [String: RemoteJSON] { if case .object(let v) = self { return v }; return [:] }
    var items: [RemoteJSON] { if case .array(let v) = self { return v }; return [] }
    var string: String? { if case .string(let v) = self { return v }; return nil }
    var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    var double: Double? {
        switch self { case .number(let v): return v; case .integer(let v): return Double(v); default: return nil }
    }
    var int: Int? {
        if case .integer(let v) = self { return Int(exactly: v) }; return nil
    }
    var display: String {
        switch self {
        case .string(let v): return Self.clean(v)
        case .integer(let v): return String(v)
        case .number(let v): return v.isFinite ? String(v) : "Unavailable"
        case .bool(let v): return v ? "Yes" : "No"
        case .null: return "Unavailable"
        default: return Self.clean(String(data: (try? JSONEncoder().encode(self)) ?? Data(), encoding: .utf8) ?? "Unavailable")
        }
    }
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            if ($0.value < 32 && ![9, 10].contains($0.value)) || (127...159).contains($0.value) ||
                (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value) {
                return UnicodeScalar(32)!
            }
            return $0
        }))
    }
    func decode<T: Decodable>(_ type: T.Type) -> T? {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: JSONEncoder().encode(self))
    }
}

enum RemoteConnectionError: LocalizedError {
    case invalid(String), transport(String)
    var errorDescription: String? {
        switch self { case .invalid(let v), .transport(let v): return v }
    }
}

struct RemoteEndpoint: Equatable, Sendable {
    static let defaultBridge = "/Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge"
    static let windowsIMU = "C:/Program Files/Time Card Studio/Remote Bridge/TimeCardRemoteBridge.exe"
    static let windowsStore = "%LOCALAPPDATA%/Microsoft/WindowsApps/AhmadByagowi.TimeCardControlCenter_s2byz2h66brw4/TimeCardRemoteBridge.exe"
    var host: String
    var bridge: String = defaultBridge
    var windowsHelper: Bool {
        if bridge == Self.windowsStore { return true }
        let bytes = Array(bridge.utf8)
        return bytes.count >= 3 && ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0])) &&
            bytes[1] == 58 && (bytes[2] == 47 || bytes[2] == 92)
    }
    func validate() throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@._:-[]")
        guard !host.isEmpty, host.utf8.count <= 255, !host.hasPrefix("-"),
              host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw RemoteConnectionError.invalid("Enter an SSH alias or user@hostname, without options, spaces or shell characters.")
        }
        guard (bridge.hasPrefix("/") || windowsHelper), bridge.utf8.count <= 4096,
              !bridge.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw RemoteConnectionError.invalid("The helper must be an absolute remote executable path without control characters.")
        }
    }
    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    func arguments(control: Bool) throws -> [String] {
        try validate()
        let command: String
        if windowsHelper {
            let executable = bridge == Self.windowsStore
                ? "(Join-Path $env:LOCALAPPDATA 'Microsoft/WindowsApps/AhmadByagowi.TimeCardControlCenter_s2byz2h66brw4/TimeCardRemoteBridge.exe')"
                : "'" + bridge.replacingOccurrences(of: "'", with: "''") + "'"
            let script = "& " + executable + (control ? " --control" : "")
            guard let bytes = script.data(using: .utf16LittleEndian) else { throw RemoteConnectionError.invalid("Invalid Windows helper path.") }
            command = "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand " + bytes.base64EncodedString()
        } else { command = Self.quote(bridge) + (control ? " --control" : "") }
        return ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
                "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes",
                "--", host, command]
    }
}

enum RemoteConnectionPreferences {
    static let modeKey = "timeCardRemoteSelected"
    static var available: Bool {
        #if APP_STORE
        false
        #else
        true
        #endif
    }
    static var launchHost: String? {
        let args = ProcessInfo.processInfo.arguments
        if let inline = args.first(where: { $0.hasPrefix("--remote-host=") }) {
            return String(inline.dropFirst("--remote-host=".count))
        }
        if let index = args.firstIndex(of: "--remote-host"), index + 1 < args.count { return args[index + 1] }
        return nil
    }
    static var initialRemote: Bool {
        available && (launchHost != nil || UserDefaults.standard.bool(forKey: modeKey))
    }
}

struct RemoteReview: Equatable, Sendable {
    let token: String, service: String, summary: String, detail: String
    let endpoint: RemoteEndpoint, generation: UUID, deadline: Double
    init(data: RemoteJSON, endpoint: RemoteEndpoint, service: String, generation: UUID, started: Double) throws {
        guard let token = data["token"].string, !token.isEmpty, token.utf8.count <= 160,
              data["service"].string == service, let seconds = data["expires_seconds"].int, (1...120).contains(seconds),
              let summary = data["summary"].string, let detail = data["detail"].string else {
            throw RemoteConnectionError.invalid("Invalid or mismatched remote review. Nothing was applied.")
        }
        self.token = token; self.service = service; self.summary = RemoteJSON.clean(summary); self.detail = RemoteJSON.clean(detail)
        self.endpoint = endpoint; self.generation = generation; deadline = started + Double(seconds)
    }
    func permits(typed: String, endpoint: RemoteEndpoint?, service: String?, generation: UUID, now: Double) -> Bool {
        typed == "APPLY" && endpoint == self.endpoint && service == self.service && generation == self.generation &&
            now.isFinite && now >= deadline - 120 && now <= deadline
    }
}

enum RemoteAction: String, Identifiable, CaseIterable {
    case generator, sa53, receive, navsat, mux, nmea
    case source, sma, frequency, pps, leds, led, gnss, atomicRefresh = "atomic-refresh"
    case atomicSet = "atomic-set", atomicAck = "atomic-ack", motion, imu, sensors, serial, profileApply = "profile-apply"
    case liveGNSS = "session-gnss", liveSerial = "session-serial", liveAtomic = "session-atomic", liveMotion = "session-motion", serialSend = "serial-send"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mux: "Select I2C branch"
        case .nmea: "Configure NMEA output"
        case .generator: "Configure generator"
        case .sa53: "Query SA5x clock"
        case .receive: "Receive bytes"
        case .navsat: "Capture satellite map"
        case .source: "Select clock source"; case .sma: "Configure SMA route"
        case .frequency: "Configure frequency counter"; case .pps: "Configure PPS"
        case .leds: "Read LED states"; case .led: "Set LED color"
        case .gnss: "Poll GNSS receiver"; case .atomicRefresh: "Read SA53 telemetry"
        case .atomicSet: "Set SA53 parameter"; case .atomicAck: "Acknowledge SA53 alarms"
        case .motion: "Read IMU snapshot"; case .imu: "Start / stop IMU reports"
        case .sensors: "Read board sensors"; case .serial: "Capture serial stream"
        case .profileApply: "Review imported profile"
        case .liveGNSS: "Start live GNSS"; case .liveSerial: "Open serial console"
        case .liveAtomic: "Start live SA53"; case .liveMotion: "Start live IMU"; case .serialSend: "Send reviewed bytes"
        }
    }
    var fields: [(label: String, example: String)] {
        switch self {
        case .mux: [("Mask (1, 2, 4 or 8 for a single branch, 0 to disconnect)", "1")]
        case .nmea: [("Enabled (0 or 1)", "1"), ("Baud", "9600"), ("Invert (0 or 1)", "0")]
        case .generator: [("Generator (1 to 4)", "1"), ("Enabled (0 or 1)", "1"),
            ("Period in ns", "1000000000"), ("Pulse width in ns", "100000000"), ("Phase in ns", "0"),
            ("Active high (0 or 1)", "1"), ("Repeat count (0 for continuous)", "0"), ("Cable delay in ns (0 to 65535)", "0")]
        case .receive: [("UART number from the port list", "0")]
        case .navsat: [("GNSS UART number", "0")]
        case .source: [("Source ID (from available sources)", "3")]
        case .sma: [("Connector, 1 to 4", "3"), ("Direction: input / output / disabled", "output"), ("Function ID, decimal or 0x hex", "0x0004")]
        case .frequency: [("Counter, 1 to 4", "1"), ("Integration seconds, 0 disables", "10")]
        case .pps: [("Core: 1 output, 2 input", "1"), ("Enabled: 0 / 1", "1"), ("Active high: 0 / 1", "1"), ("Width, milliseconds", "100"), ("Signed cable delay, nanoseconds", "0")]
        case .led: [("LED: 0 GNSS1, 1 GNSS2, 2..5 SMA1..4", "4"), ("Red, 0..255", "255"), ("Green, 0..255", "170"), ("Blue, 0..255", "0"), ("Current, 0..255", "16")]
        case .gnss: [("Port: 0 GNSS1, 1 GNSS2", "0"), ("Baud rate", "115200"), ("UBX poll", "NAV-SAT")]
        case .atomicSet: [("Parameter from supported list", "TauPps0"), ("Integer value", "100")]
        case .imu: [("Action: start / stop", "start")]
        case .serial: [("Port: 0 GNSS1, 1 GNSS2, 2 MAC, 3 NMEA", "0"), ("Baud rate", "115200"), ("Capture seconds, 1..5", "2")]
        case .liveGNSS: [("Port: 0 GNSS1, 1 GNSS2", "0"), ("Baud rate", "115200"), ("Read-only UBX polls: 0 off / 1 on", "1")]
        case .liveSerial: [("Port: 0 GNSS1, 1 GNSS2, 2 MAC, 3 NMEA", "0"), ("Baud rate (8N1)", "115200")]
        case .serialSend: [("Hexadecimal bytes, 1 to 256 bytes", "b5 62 0a 04 00 00 0e 34")]
        default: []
        }
    }
    var warning: String {
        switch self {
        case .liveGNSS, .liveSerial, .liveAtomic, .liveMotion:
            "Close older card-control apps and unrelated tools first. Updated same-user clients coordinate I/O and pause local polling while this session owns the card. One acquisition session runs at a time. UART baud remains selected; IMU report start/stop is volatile. No persistent receiver, oscillator or clock settings change."
        case .serialSend:
            "Raw UART bytes can change the attached device's configuration. Review every byte. A successful transmission is not a device acknowledgement. Unknown or partial writes are never retried automatically."
        case .gnss, .serial, .atomicRefresh, .atomicSet, .atomicAck:
            "Stop GNSS/SA53 monitoring in the remote GUI, TUI and other serial clients first. UART transactions set baud and consume data. The driver has no cross-process UART lease."
        case .motion, .imu, .sensors, .led, .leds:
            "Peripheral I/O is explicit, not automatic. Stop competing peripheral clients. Other applications' IMU sessions and automatic LED policies may interfere."
        case .generator:
            "Check connected equipment and routed outputs. Use a pulse width shorter than the period. To stop without programming timing, enter zero for period, pulse and phase."
        case .sa53:
            "Only query a compatible SA5x clock. This sets UART 2 to 57600 baud and consumes pending bytes. Close other serial clients first."
        case .navsat, .receive:
            "This reads and consumes bytes at the existing baud rate. Stop other readers first."
        case .pps:
            "Width is in milliseconds, delay in nanoseconds. Enter zero for unsupported polarity/width/delay fields. Review the engine's writable mask."
        default:
            "Changes affect the selected remote card. Stop competing configuration writers. Baseline validation and readback do not establish UTC traceability."
        }
    }
    var startsSession: Bool { [.liveGNSS, .liveSerial, .liveAtomic, .liveMotion].contains(self) }
    // Routine monitoring never includes setters, alarm acknowledgement,
    // profile application or arbitrary serial TX.
    var isRoutineMonitoring: Bool {
        [.leds, .sensors, .motion, .imu, .atomicRefresh, .gnss, .serial,
         .liveGNSS, .liveSerial, .liveAtomic, .liveMotion].contains(self)
    }
    var maximumArgumentBytes: Int { self == .serialSend ? 768 : 160 }
}

enum RemoteMonitorWorkspace: String {
    case gnss, atomic, motion, leds
    var action: RemoteAction {
        switch self { case .gnss: .liveGNSS; case .atomic: .liveAtomic; case .motion: .liveMotion; case .leds: .leds }
    }
    var arguments: [String] { self == .gnss ? ["0", "115200", "1"] : [] }
    var capability: String {
        switch self { case .gnss, .atomic: "UART"; case .motion: "Fused IMU"; case .leds: "LEDs" }
    }
}

enum RemoteFiles {
    static func readProfile(_ url: URL) throws -> RemoteJSON {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw RemoteConnectionError.invalid("Cannot open this profile file.") }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), (0...65_536).contains(info.st_size) else {
            throw RemoteConnectionError.invalid("Profile must be a regular file no larger than 64 KiB.")
        }
        var bytes = [UInt8](repeating: 0, count: 65_537)
        var used = 0
        while used < bytes.count {
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!.advanced(by: used), $0.count - used) }
            if n == 0 { break }; if n < 0 { if errno == EINTR { continue }; throw RemoteConnectionError.invalid("Profile read failed.") }
            used += n
        }
        guard used <= 65_536 else { throw RemoteConnectionError.invalid("Profile grew beyond the size limit.") }
        return try JSONDecoder().decode(RemoteJSON.self, from: Data(bytes.prefix(used)))
    }
    static func export(_ value: RemoteJSON, to url: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(value); data.append(10)
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RemoteConnectionError.invalid("Cannot create file. Existing files are never overwritten.") }
        defer { Darwin.close(fd) }
        var used = 0
        while used < data.count {
            let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: used), $0.count - used) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw RemoteConnectionError.invalid("Export incomplete. Check disk space and permissions.") }
            used += n
        }
        guard fsync(fd) == 0 else { throw RemoteConnectionError.invalid("Could not flush the export to disk.") }
    }
}

// Windows schema 1 uses quaternion components in x,y,z,w order. Receipt
// time is local and is used only to age samples and place points on a trend.
struct WindowsIMUReading: Decodable, Sendable {
    let service, chip: String
    let quaternion, acceleration, linear, gravity, gyro, magnetic: [Double]
    let roll, pitch, heading: Double
    let calibration: Int
    let temperature: Double?
    var valid: Bool {
        guard chip == "BNO08x" || chip == "BNO055", quaternion.count == 4,
              [acceleration, linear, gravity, gyro, magnetic].allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }),
              heading.isFinite, pitch.isFinite, roll.isFinite, temperature?.isFinite != false,
              (0...3).contains(calibration) else { return false }
        return (0.64...1.44).contains(quaternion.reduce(0.0) { $0 + $1 * $1 })
    }
    var magnitude: Double { sqrt(linear.reduce(0.0) { $0 + $1 * $1 }) }
}

struct WindowsIMUPoint: Identifiable, Sendable {
    let id: Double
    let sample: WindowsIMUReading
    func fresh(at uptime: Double) -> Bool { (0...1.5).contains(uptime - id) }
}
