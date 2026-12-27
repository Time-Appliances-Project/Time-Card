// SPDX-License-Identifier: BSD-3-Clause
import Foundation

struct CalibrationTrace: Codable, Sendable, Identifiable {
    let Clock: String
    let PhaseNs: [Double]
    let Ppm, ResidualNs: Double
    let CorrectionPpm, Scale: Double?
    var id: String { Clock }
}

struct CalibrationReport: Codable, Sendable {
    let Reference, StartedUtc, State: String
    let Target: String?
    let Seconds, Elapsed, Edges, Fixes, Pulses, Satellites, AccuracyNs, Supervisor, PtmPairs, MaxRttNs: Int
    let X1MinusRootPpm: Double?
    let Finished, Restored: Bool
    let Traces: [CalibrationTrace]

    func validate(duration: Int, ptm: Bool) throws {
        let allowed = Set(["WiWi PHC", "Windows", "TGPIO counter", "X1 PHC", "PCIe root"])
        let names = Set(Traces.map(\.Clock))
        guard Seconds == duration, (0...duration+10).contains(Elapsed), (0...duration+2).contains(Edges), names.count == Traces.count,
              names.isSubset(of: allowed), names.isSuperset(of: ["WiWi PHC","Windows"]),
              names.contains("PCIe root") == ptm, names.contains("X1 PHC") == ptm,
              !ptm || PtmPairs >= 2, !ptm || !Finished || X1MinusRootPpm != nil, !Finished || (Restored && Edges >= duration-2),
              Traces.allSatisfy({ $0.PhaseNs.count == Edges &&
                  ($0.CorrectionPpm == nil || (Finished && Restored && Fixes >= 2 && Pulses >= 2 && $0.Scale != nil)) }) else {
            throw RemoteConnectionError.invalid("Incomplete or inconsistent GNSS calibration response.")
        }
    }

    var csv: String {
        var lines = ["start_utc,elapsed_s,clock,phase_ns,ppm,residual_rms_ns,correction_ppm,interval_scale,gnss_frames,tp_frames,ptm_pairs,pps_supervisor,restored"]
        for t in Traces {
            let correction = t.CorrectionPpm.map { String($0) } ?? ""
            let scale = t.Scale.map { String($0) } ?? ""
            let date = StartedUtc.filter { $0.isNumber || "T:.-Z".contains($0) }
            for (i,v) in t.PhaseNs.enumerated() {
                lines.append("\(date),\(i),\(t.Clock),\(v),\(t.Ppm),\(t.ResidualNs),\(correction),\(scale),\(Fixes),\(Pulses),\(PtmPairs),\(Supervisor),\(Restored)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// All clocks are sampled on one host. SSH carries snapshots, never timestamps
// used to fit frequency. The review token lives only inside this connection.
actor CalibrationSession {
    private let transport: any RemoteBridgeTransport
    private var token: String?
    private var service = ""
    private var duration = 0
    private var ptm = false
    init(endpoint: RemoteEndpoint) throws {
        guard endpoint.windowsHelper else { throw RemoteConnectionError.invalid("Choose a Windows Studio bridge.") }
        transport = try RemoteSSHTransport(endpoint: endpoint, control: true)
    }
    init(testTransport: any RemoteBridgeTransport) { transport = testTransport }

    func close() { transport.close() }
    private func call(_ op: String, _ parameters: [String:RemoteJSON] = [:]) throws -> RemoteJSON {
        var p = parameters
        p["op"] = .string(op)
        let result = try transport.request(.object(p))
        guard result["ok"].bool == true else {
            throw RemoteConnectionError.invalid(result["error"].display)
        }
        return result["data"]
    }

    func cards() throws -> [RemoteJSON] { try call("snapshot")["cards"].items }

    func review(reference: String, target: String, seconds: Int, initialize: Bool) throws -> String {
        token = nil
        guard !reference.isEmpty, [60,120,300].contains(seconds) else {
            throw RemoteConnectionError.invalid("Choose a reference and duration.")
        }
        let snapshot = try call("snapshot", ["service":.string(reference)])
        guard snapshot["service"].string == reference,
              snapshot["features"].items.contains(.string("gnss-calibration-v1")) else {
            throw RemoteConnectionError.invalid("This Windows bridge needs the GNSS calibration update.")
        }
        let result = try call("prepare", ["service":.string(reference), "action":.string("gnss-calibration"),
           "args":.array([.string(target),.string(String(seconds)),.string(initialize ? "115200" : "keep")])])["review"]
        guard result["service"].string == reference, let key = result["token"].string, !key.isEmpty else {
            throw RemoteConnectionError.invalid("Invalid calibration review.")
        }
        token = key; service = reference; ptm = target != "none"; duration = seconds
        return result["summary"].display + "\n" + result["detail"].display
    }

    func start() throws {
        guard let key = token else { throw RemoteConnectionError.invalid("Review the reference and target again.") }
        token = nil
        let response = try call("apply", ["service":.string(service),"token":.string(key)])
        guard response["started"].bool == true else { throw RemoteConnectionError.invalid("Capture did not start.") }
    }
    func poll(stop: Bool = false) throws -> CalibrationReport? {
        let result = try call(stop ? "calibration-stop" : "calibration-status")
        if result["cancelled"].bool == true { throw CancellationError() }
        if result["report"] == .null { return nil }
        let report = try JSONDecoder().decode(CalibrationReport.self, from: JSONEncoder().encode(result["report"]))
        try report.validate(duration:duration, ptm:ptm)
        return report
    }
}
