/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

// Opt-in hardware acceptance only. Start/stop reviewed volatile acquisition;
// never send arbitrary serial bytes, persistent settings or clock adjustments.
@main enum RemoteStreamLiveCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--ack-hardware-session",
              let kind = RemoteSessionKind(rawValue: CommandLine.arguments[3]),
              let duration = Double(CommandLine.arguments[4]), (8...60).contains(duration) else {
            throw RemoteConnectionError.invalid("Usage: remote-stream-live-check --ack-hardware-session user@host gnss|atomic|motion|serial seconds(8..60)")
        }
        setbuf(stdout, nil)
        let endpoint = RemoteEndpoint(host: CommandLine.arguments[2])
        let transport = try RemoteSSHTransport(endpoint: endpoint, control: true)
        let observer = try RemoteSSHTransport(endpoint: endpoint, control: false)
        defer { transport.close(); observer.close() }
        func rpc(_ fields: [String: RemoteJSON], observerOnly: Bool = false) throws -> RemoteJSON {
            let response = try (observerOnly ? observer : transport).request(.object(fields))
            guard response["protocol"].int == 1, response["ok"].bool == true else {
                throw RemoteConnectionError.invalid(response["error"].display)
            }
            return response["data"]
        }
        let before = try rpc(["op": .string("snapshot")])
        guard (before["bridge_build"].int ?? 0) >= 2, before["features"].items.contains(.string("sessions-v1")),
              before["connected"].bool == true, let service = before["service"].string else {
            throw RemoteConnectionError.invalid("Updated helper and one connected card required.")
        }
        let args = kind == .gnss ? ["0", "115200", "1"] : kind == .serial ? ["0", "115200"] : []
        let spec = try RemoteSessionSpec(action: "session-" + kind.rawValue, args: args)
        let plan = try rpc(["op": .string("prepare"), "service": .string(service),
            "action": .string("session-" + kind.rawValue), "args": .array(args.map(RemoteJSON.string))])
        guard plan["review"]["summary"].string == spec.summary, plan["review"]["service"].string == service,
              let token = plan["review"]["token"].string else { throw RemoteConnectionError.invalid("Unexpected start review.") }
        let applied = try rpc(["op": .string("apply"), "service": .string(service), "token": .string(token)])
        var session = try RemoteSessionStatus(applied["session"], service: service)
        let id = session.id
        var stopped = false
        defer {
            if !stopped {
                _ = try? rpc(["op": .string("session-stop"), "service": .string(service), "session": .string(id)])
            }
        }
        print("START \(kind.rawValue) service=\(service) session=\(id), duration=\(Int(duration))s")
        let began = RemoteSessionClock.now()
        var lastLog = -10.0, seenFresh = false, seenGeometry = false, seenMotion = false, bytes = 0
        var observerChecked = false
        while RemoteSessionClock.now() - began < duration {
            let response = try rpc(["op": .string("session-read"), "service": .string(service), "session": .string(id)])
            let next = try RemoteSessionStatus(response["session"], service: service)
            guard next.id == id, next.kind == kind, next.sequence >= session.sequence, next.active else {
                throw RemoteConnectionError.invalid("Acquisition failed or changed: " + next.value["message"].display)
            }
            session = next; seenFresh = seenFresh || session.fresh()
            let data = session.value["data"]
            seenGeometry = seenGeometry || !data["satellites"].items.isEmpty
            seenMotion = seenMotion || !data["motion"]["quaternion"].fields.isEmpty
            bytes = max(bytes, data["received_bytes"].int ?? 0)
            if !observerChecked && session.sequence > 0 {
                let core = try rpc(["op": .string("snapshot"), "service": .string(service)], observerOnly: true)
                guard core["service"].string == service, core["connected"].bool == true else {
                    throw RemoteConnectionError.invalid("Independent core reads failed during acquisition.")
                }
                observerChecked = true; print("PASS independent observe-only core reads during ownership")
            }
            let elapsed = RemoteSessionClock.now() - began
            if elapsed - lastLog >= 5 {
                print("LIVE \(kind.rawValue) t=\(Int(elapsed))s state=\(session.state) seq=\(session.sequence) fresh=\(session.fresh()) bytes=\(bytes) satellites=\(data["satellites"].items.count) imuReports=\(data["motion"]["reportCount"].display)")
                lastLog = elapsed
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let final = session.value["data"]
        let stopResult = try rpc(["op": .string("session-stop"), "service": .string(service), "session": .string(id)])
        let end = try RemoteSessionStatus(stopResult["session"], service: service)
        guard end.id == id, end.state == "stopped", !end.fresh() else {
            throw RemoteConnectionError.invalid("Stop not confirmed: " + end.value["message"].display)
        }
        stopped = true
        let after = try rpc(["op": .string("snapshot"), "service": .string(service)])
        func configuration(_ value: RemoteJSON) -> RemoteJSON {
            .object(["source": value["clock"]["source"], "sma": value["sma"],
                "pps1": .object(value["pps1"].fields.filter { ["control", "cableDelayRaw", "polarity", "pulseWidth"].contains($0.key) }),
                "pps2": .object(value["pps2"].fields.filter { ["control", "cableDelayRaw", "polarity", "pulseWidth"].contains($0.key) })])
        }
        guard configuration(before) == configuration(after), seenFresh, observerChecked else {
            throw RemoteConnectionError.invalid("Configuration changed, or acquisition never became fresh.")
        }
        switch kind {
        case .gnss:
            print("GNSS receiver=\(final["identity"].display); survey=\(final["survey"].display); RF blocks=\(final["rf"].items.count); UART errors=\(final["uart_errors"].display); rejected frames=\(final["bad_frames"].display)")
            guard seenGeometry && bytes > 0 else { throw RemoteConnectionError.invalid("No complete live satellite geometry received.") }
        case .motion:
            guard seenMotion && session.sequence >= 3 else { throw RemoteConnectionError.invalid("No continuous valid IMU orientation.") }
        case .atomic:
            print("SA53 device=\(final["atomic"]["values"]["device?"].display); PPS=\(final["atomic"]["values"]["PpsInDetected"].display); alarms=\(final["alarms"].display); phase_ns=\(final["phase_ns"].display); warnings=\(final["atomic"]["warnings"].items.count)")
            for warning in final["atomic"]["warnings"].items { print("SA53 warning: \(warning.display)") }
            guard final["atomic"]["values"]["device?"].string?.lowercased().contains("sa5") == true else {
                throw RemoteConnectionError.invalid("SA53 identity not received.")
            }
        case .serial:
            guard bytes > 0, session.value["events"].items.allSatisfy({ $0["direction"].string == "RX" }) else {
                throw RemoteConnectionError.invalid("Passive serial acceptance failed.")
            }
        }
        print("PASS \(kind.rawValue): fresh acquisition, confirmed stop, unchanged source/SMA/PPS configuration. No persistent or clock writes.")
    }
}
