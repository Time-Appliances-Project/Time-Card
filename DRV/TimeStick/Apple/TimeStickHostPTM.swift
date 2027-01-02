import Foundation

struct TimeStickHostPTMSample {
    let serial: String, mac: String
    let session: UInt64, host: UInt64, before: UInt64, after: UInt64
    let instant: TimeStickInstant
    let window: Double, generation: UInt32, sequence: UInt32
    // This bound includes the entire observed request interval. A small fit
    // residual alone cannot establish the host reference's absolute accuracy.
    let requestBound: Double
    let referenceUncertainty: Double
    init(_ value: [String: Any], serial: String, mac: String) throws {
        func number(_ name: String) throws -> UInt64 {
            guard let n = value[name] as? NSNumber, n.doubleValue.isFinite,
                  n.doubleValue >= 0, n.doubleValue < 18_446_744_073_709_551_616,
                  n.doubleValue.rounded(.towardZero) == n.doubleValue else {
                throw TimeStickClockError("Invalid PTM field: \(name).")
            }
            return n.uint64Value
        }
        if let error = value["error"] as? String { throw TimeStickClockError(error) }
        guard value["serial"] as? String == serial, value["mac"] as? String == mac,
              try number("version") == 2 else { throw TimeStickClockError("PTM device identity or reference format differs from this app.") }
        self.serial = serial; self.mac = mac
        session = try number("session"); host = try number("hostTicks")
        before = try number("beforeTicks"); after = try number("afterTicks")
        let seconds = try number("seconds"), nanos = try number("nanoseconds")
        let width = try number("captureWindowNs"), gen = try number("generation"), seq = try number("sequence")
        guard session != 0, after >= before, host != 0, seconds <= 0xffffffffffff, nanos < 1_000_000_000,
              (1...5000).contains(width), gen <= UInt32.max, (1...UInt64(UInt32.max)).contains(seq),
              TimeStickHostClock.interval(after, before) <= 100e6,
              TimeStickHostClock.interval(host, before) >= -250_000,
              TimeStickHostClock.interval(after, host) >= -250_000 else {
            throw TimeStickClockError("PTM capture timing is invalid.")
        }
        instant = try TimeStickInstant(seconds: Int64(seconds), nanoseconds: Int64(nanos))
        window = Double(width); generation = UInt32(gen); sequence = UInt32(seq)
        let referenceBound = try number("referenceUncertaintyNs")
        let referenceBracket = try number("referenceBracketNs")
        guard (1...100_000).contains(referenceBracket),
              referenceBound == 200_000 + (referenceBracket + 1)/2 else {
            throw TimeStickClockError("The USB frame reference uncertainty is invalid.")
        }
        referenceUncertainty = Double(referenceBound)
        requestBound = referenceUncertainty + max(abs(TimeStickHostClock.interval(host,before)),
                           abs(TimeStickHostClock.interval(after,host))) + window/2 + TimeStickHostClock.scale
    }
    func check(after previous: Self) throws {
        guard session == previous.session, serial == previous.serial, mac == previous.mac,
              generation == previous.generation, sequence > previous.sequence, host > previous.host else {
            throw TimeStickClockError("The PTM attachment or counter generation changed. Synchronize again.")
        }
    }
    func snapshot(now: UInt64) -> [String: Any] {
        let age = max(0,TimeStickHostClock.interval(now,after)/1e9)
        return ["state":age < 1 ? "host-correlated":"stale", "supported":true, "valid":age < 1,
            "ageSeconds":age, "captureWindowNs":window, "requestBoundNs":requestBound,
            "referenceUncertaintyNs":referenceUncertainty,
            "generation":generation, "sequence":sequence, "superSpeed":true,
            "usbActive":true, "calibrated":true, "hostCorrelated":true,
            "atomicCapture":false, "usedForClockFit":true, "accuracyQualified":false]
    }
}

#if targetEnvironment(macCatalyst) || os(macOS)
@objc(ISPCSPTMNative) protocol TimeStickPTMNative: NSObjectProtocol {
    init()
    @objc(sampleSerial:mac:) func sampleSerial(_ serial: String, mac: String) -> NSDictionary
    func close()
}
#endif

/// Serial queue isolates bounded USB requests from the UI and MIDI callbacks.
/// The native component inherits the app sandbox and its USB entitlement.
final class TimeStickHostPTM: @unchecked Sendable {
    private let queue = DispatchQueue(label:"org.ispcs.clock.ptm",qos:.userInitiated)
    #if targetEnvironment(macCatalyst) || os(macOS)
    private var native: TimeStickPTMNative?
    #endif
    var available: Bool {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return NSClassFromString("ISPCSPTMBridge") is TimeStickPTMNative.Type
        #else
        return false
        #endif
    }
    func sample(serial: String, mac: String) async throws -> TimeStickHostPTMSample {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    #if targetEnvironment(macCatalyst) || os(macOS)
                    if self.native == nil {
                        guard let type = NSClassFromString("ISPCSPTMBridge") as? TimeStickPTMNative.Type else {
                            throw TimeStickClockError("The Mac PTM component is incompatible.")
                        }
                        self.native = type.init()
                    }
                    guard let value = self.native?.sampleSerial(serial,mac:mac) as? [String:Any] else {
                        throw TimeStickClockError("The Mac PTM component returned no capture.")
                    }
                    continuation.resume(returning:try TimeStickHostPTMSample(value,serial:serial,mac:mac))
                    #else
                    throw TimeStickClockError("Host PTM timestamps are unavailable on this platform.")
                    #endif
                } catch { continuation.resume(throwing:error) }
            }
        }
    }
    func close() async {
        await withCheckedContinuation { continuation in
            queue.async {
                #if targetEnvironment(macCatalyst) || os(macOS)
                self.native?.close(); self.native = nil
                #endif
                continuation.resume()
            }
        }
    }
}
