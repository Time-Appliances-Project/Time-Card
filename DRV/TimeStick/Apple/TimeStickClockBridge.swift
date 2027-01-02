import Foundation
import Darwin

struct TimeStickClockError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Firmware 73's PHC/USB-counter bracket. It is deliberately not converted into
/// a host clock observation: CoreMIDI supplies no matching host PTM timestamp.
struct TimeStickPTMCapture {
    let status: UInt32, flags: UInt32, generation: UInt32, sequence: UInt32
    let arrival: UInt64
    let windowNs: Double?
    let usbCounter: UInt32?
    init(packet: TimeStickGNSSPacket, arrival: UInt64) throws {
        guard packet.version == 6, packet.kind == 0x44, packet.raw.count == 88,
              packet.raw[8] == 9, packet.result == 0 else { throw TimeStickClockError("Invalid PTM capture reply.") }
        status=packet.uint(16); flags=packet.uint(20); generation=packet.uint(24); sequence=packet.uint(28)
        self.arrival=arrival
        guard status<=7, flags & ~15 == 0 else { throw TimeStickClockError("Invalid PTM capture status.") }
        if status == 0 {
            let counter=packet.uint(60)
            let before=try TimeStickInstant(seconds:Int64(packet.uint(52)) | Int64(packet.uint(56))<<32, nanoseconds:Int64(packet.uint(48)))
            let after=try TimeStickInstant(seconds:Int64(packet.uint(68)) | Int64(packet.uint(72))<<32, nanoseconds:Int64(packet.uint(64)))
            let width=after.difference(before)
            guard flags == 15, sequence != 0, packet.uint(36)&7 == 7,
                  packet.uint(40) != 0, (1...32).contains(packet.uint(44)),
                  packet.uint(56)&0xffff0000 == 0, packet.uint(72)&0xffff0000 == 0,
                  counter>>27 == 0, counter&8191 < 7500,
                  width>0, width<=5000, packet.uint(76)&0x1000003 == 0x1000000,
                  packet.uint(80)&0x1000003 == 0x1000000, (1...512).contains(packet.uint(84)) else {
                throw TimeStickClockError("PTM capture failed its clock, counter or DMA checks.")
            }
            windowNs=width; usbCounter=counter
        } else { windowNs=nil; usbCounter=nil }
    }
    func snapshot(now: UInt64) -> [String: Any] {
        let age=max(0,TimeStickHostClock.interval(now,arrival)/1e9)
        let names=["captured","not-ready","busy","timeout","engine-fault","invalid-clock","invalid-counter","invalid-window"]
        var result:[String:Any]=["state":age>2.5 ? "stale":names[Int(status)], "supported":true,
            "valid":status==0 && age<=2.5,"ageSeconds":age,"generation":generation,"sequence":sequence,
            "superSpeed":flags&1 != 0,"usbActive":flags&2 != 0,"calibrated":flags&12 == 12,
            "hostCorrelated":false,"atomicCapture":false,"usedForClockFit":false]
        if status==0 && age<=2.5 { result["captureWindowNs"]=windowNs;result["usbCounter"]=usbCounter }
        return result
    }
}

/// Absolute epochs stay split into integers. Double is used only for bounded differences.
struct TimeStickInstant: Equatable {
    var seconds: Int64
    var nanoseconds: Int64
    init(seconds: Int64, nanoseconds: Int64) throws {
        guard seconds >= 0, seconds <= 0xffffffffffff, (0..<1_000_000_000).contains(nanoseconds) else {
            throw TimeStickClockError("Invalid hardware timestamp.")
        }
        self.seconds = seconds; self.nanoseconds = nanoseconds
    }
    func adding(_ ns: Double) throws -> Self {
        guard ns.isFinite, abs(ns) < 4e18 else { throw TimeStickClockError("Clock interval is outside the supported range.") }
        let delta = Int64(ns.rounded()), sum = nanoseconds + delta % 1_000_000_000
        var s = seconds + delta / 1_000_000_000, n = sum
        if n < 0 { s -= 1; n += 1_000_000_000 }
        if n >= 1_000_000_000 { s += 1; n -= 1_000_000_000 }
        return try Self(seconds: s, nanoseconds: n)
    }
    func difference(_ other: Self) -> Double {
        Double(seconds - other.seconds) * 1e9 + Double(nanoseconds - other.nanoseconds)
    }
    var dictionary: [String: Any] { ["seconds": String(seconds), "nanoseconds": Int(nanoseconds)] }
}

enum TimeStickHostClock {
    static let scale: Double = {
        var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()
    static func now() -> UInt64 { mach_absolute_time() }
    static func interval(_ later: UInt64, _ earlier: UInt64) -> Double {
        later >= earlier ? Double(later - earlier) * scale : -Double(earlier - later) * scale
    }
    static func advance(_ ticks: UInt64, nanoseconds: Double) throws -> UInt64 {
        guard nanoseconds.isFinite, abs(nanoseconds) < 60e9 else { throw TimeStickClockError("Scheduling interval exceeded one minute.") }
        let delta = Int64((nanoseconds / scale).rounded())
        if delta >= 0 {
            let result = ticks.addingReportingOverflow(UInt64(delta))
            guard !result.overflow else { throw TimeStickClockError("Host clock overflow.") }; return result.partialValue
        }
        guard ticks >= UInt64(-delta) else { throw TimeStickClockError("Host clock underflow.") }
        return ticks - UInt64(-delta)
    }
    static func wallAnchor() throws -> (UInt64, TimeStickInstant) {
        let before = now(); var value = timespec()
        guard clock_gettime(CLOCK_REALTIME, &value) == 0 else { throw TimeStickClockError("Could not read system time.") }
        let after = now()
        guard interval(after, before) < 1e6 else { throw TimeStickClockError("System time observation was delayed.") }
        return (before + (after - before) / 2, try TimeStickInstant(seconds: Int64(value.tv_sec), nanoseconds: Int64(value.tv_nsec)))
    }
}

struct TimeStickClockObservation {
    let sent: UInt64, received: UInt64, callback: UInt64
    let rx: TimeStickInstant, tx: TimeStickInstant
    let run: UInt32, clockGeneration: UInt32, addend: UInt32
    let hostControlled: Bool, midiTimestampUsed: Bool
    var hostPTM: TimeStickHostPTMSample? = nil
    var midpoint: UInt64 { hostPTM?.host ?? (sent + (received - sent) / 2) }
    func mappedTime() throws -> TimeStickInstant { try hostPTM?.instant ?? rx.adding(deviceProcessing/2) }
    var roundTrip: Double { TimeStickHostClock.interval(received, sent) }
    var deviceProcessing: Double { tx.difference(rx) }
    var uncertainty: Double { hostPTM?.requestBound ?? (max(0, roundTrip - deviceProcessing) / 2 + deviceProcessing * 0.001) }
    static func decode(_ raw: [UInt8], sent: UInt64, received: UInt64, callback: UInt64, midiTimestampUsed: Bool) throws -> Self {
        guard raw.count == 64, raw[8] == 8, raw[29] == 127,
              received >= sent, callback >= received else { throw TimeStickClockError("Invalid clock exchange response.") }
        guard raw[9] == 0, raw[10] == 2, raw[31] == 1 else {
            throw TimeStickClockError("Time Stick clock is not ready. Start PTP and wait for a reference, or select Device to Time Stick.")
        }
        func uint(_ at: Int, _ count: Int) -> UInt64 { (0..<count).reduce(0) { $0 | UInt64(raw[at+$1]) << ($1*8) } }
        guard uint(60, 4) & ~3 == 0, uint(60, 4) & 1 != 0 else { throw TimeStickClockError("Time Stick clock is not running. Start PTP or select iPhone to Time Stick.") }
        let observation = Self(sent: sent, received: received, callback: callback,
            rx: try TimeStickInstant(seconds: Int64(uint(32, 6)), nanoseconds: Int64(uint(38, 4))),
            tx: try TimeStickInstant(seconds: Int64(uint(42, 6)), nanoseconds: Int64(uint(48, 4))),
            run: UInt32(uint(16, 4)), clockGeneration: UInt32(uint(52, 4)), addend: UInt32(uint(56, 4)),
            hostControlled: uint(60, 4) & 2 != 0, midiTimestampUsed: midiTimestampUsed)
        guard observation.roundTrip > 0, observation.roundTrip < 250e6,
              observation.deviceProcessing >= 0, observation.deviceProcessing <= observation.roundTrip + 1_000 else {
            throw TimeStickClockError("Clock exchange was delayed or crossed a clock adjustment.")
        }
        return observation
    }
}

/// A bounded affine fit, using the lowest-delay observations. Its uncertainty is an estimate,
/// not a hardware timestamp guarantee or an independent UTC accuracy measurement.
struct TimeStickClockFit {
    private(set) var samples: [TimeStickClockObservation] = []
    private(set) var anchor: TimeStickInstant?
    private(set) var hostAnchor: UInt64 = 0
    private(set) var rate = 1.0
    private(set) var uncertainty = Double.infinity
    private(set) var residual = Double.infinity
    private(set) var last: UInt64 = 0
    private(set) var revision: UInt64 = 0
    private var fitted = false
    mutating func reset() { samples.removeAll(); fitted = false; anchor = nil; rate = 1; uncertainty = .infinity; residual = .infinity; last = 0; revision &+= 1 }
    mutating func add(_ value: TimeStickClockObservation) throws {
        if let old = samples.last {
            guard value.sent > old.sent else { throw TimeStickClockError("Clock observations arrived out of order.") }
            if old.run != value.run || old.clockGeneration != value.clockGeneration ||
                (old.hostPTM == nil) != (value.hostPTM == nil) { reset() }
            if let previous = old.hostPTM, let current = value.hostPTM { try current.check(after:previous) }
        }
        if let prediction = try? time(at: value.midpoint), !samples.isEmpty,
           abs(prediction.difference(try value.mappedTime())) > 50e6 {
            reset(); throw TimeStickClockError("Time Stick clock stepped. Synchronize again before playing pulses.")
        }
        samples.append(value)
        samples.removeAll { TimeStickHostClock.interval(value.received, $0.received) > 15e9 }
        if samples.count > 48 { samples.removeFirst(samples.count - 48) }
        last = value.hostPTM?.host ?? value.received
        let minimum = samples.map(\.uncertainty).min()!
        let chosen = samples.filter { $0.uncertainty <= minimum + 250_000 }
        let origin = chosen[0], base = try origin.mappedTime()
        hostAnchor = origin.midpoint
        let x = chosen.map { TimeStickHostClock.interval($0.midpoint, hostAnchor) }
        let y = try chosen.map { try $0.mappedTime().difference(base) }
        let n = Double(x.count), mx = x.reduce(0,+)/n, my = y.reduce(0,+)/n
        let xx = x.reduce(0) { $0 + pow($1-mx,2) }
        let span = (x.max() ?? 0) - (x.min() ?? 0)
        fitted = chosen.count >= 4 && span >= 500e6 && xx > 0
        if fitted {
            rate = zip(x,y).reduce(0) { $0 + ($1.0-mx)*($1.1-my) } / xx
            guard rate.isFinite, abs(rate-1) <= 0.002 else { reset(); throw TimeStickClockError("Clock rate estimate is outside its supported range.") }
        } else { rate = 1 }
        let intercept = my-rate*mx
        anchor = try base.adding(intercept)
        residual = zip(x,y).map { abs($0.1 - (intercept+rate*$0.0)) }.max() ?? 0
        uncertainty = (chosen.map(\.uncertainty).max() ?? minimum) + residual + 1_000
    }
    func time(at host: UInt64) throws -> TimeStickInstant {
        guard let anchor else { throw TimeStickClockError("Clock correlation is not ready.") }
        let elapsed = TimeStickHostClock.interval(host, hostAnchor)
        guard abs(elapsed) <= 60e9 else { throw TimeStickClockError("Clock correlation expired.") }
        return try anchor.adding(rate*elapsed)
    }
    func host(at value: TimeStickInstant) throws -> UInt64 {
        guard let anchor else { throw TimeStickClockError("Clock correlation is not ready.") }
        return try TimeStickHostClock.advance(hostAnchor, nanoseconds: value.difference(anchor)/rate)
    }
    func estimatedUncertainty(at now: UInt64) -> Double {
        uncertainty + max(0, TimeStickHostClock.interval(now,last))*0.0002
    }
    func locked(at now: UInt64, limit: Double = 5e6) -> Bool {
        guard fitted, samples.count >= 4, let first = samples.first, let latest = samples.last,
              TimeStickHostClock.interval(latest.received, first.received) >= 500e6,
              now >= last, TimeStickHostClock.interval(now,last) < 1e9 else { return false }
        return estimatedUncertainty(at: now) <= limit && residual < 1e6
    }
}

/// Keeps the timestamp of the first byte, even when a response spans MIDI packets.
struct TimeStickClockFramer {
    private var partial: [UInt8] = []
    private var first: UInt64 = 0
    mutating func feed(_ bytes: [UInt8], timestamp: UInt64) -> [([UInt8], UInt64)] {
        var frames: [([UInt8], UInt64)] = []
        for byte in bytes {
            if byte >= 0xf8 { continue }
            if byte == 0xf0 { partial = [byte]; first = timestamp; continue }
            guard !partial.isEmpty else { continue }
            if partial.count >= 140 || (byte >= 128 && byte != 0xf7) { partial.removeAll(keepingCapacity: true); continue }
            partial.append(byte)
            if byte == 0xf7 {
                defer { partial.removeAll(keepingCapacity: true) }
                guard partial.count == 140, Array(partial.prefix(7)) == [0xf0,0x7d,0x54,0x53,0x4b,3,0x21] else { continue }
                var raw: [UInt8] = []
                for i in stride(from: 7, to: 139, by: 2) {
                    guard partial[i] < 128, partial[i+1] < 2 else { raw.removeAll(); break }
                    raw.append(partial[i] | partial[i+1]<<7)
                }
                guard raw.count == 66, raw[8] == 8,
                      TimeStickMIDIControl.crc(Array(raw.prefix(64))) == UInt16(raw[64]) | UInt16(raw[65])<<8 else { continue }
                frames.append((Array(raw.prefix(64)), first))
            }
        }
        return frames
    }
}
