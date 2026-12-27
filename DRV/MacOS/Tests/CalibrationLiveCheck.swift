// SPDX-License-Identifier: BSD-3-Clause
import Foundation

// Opt-in test on a dedicated lab host. Never guesses between multiple devices.
@main enum CalibrationLiveCheck {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 && ["--cancel","--x1"].contains(args[3]) else {
            throw RemoteConnectionError.invalid("Expected SSH host, Windows bridge path and --cancel or --x1")
        }
        let session = try CalibrationSession(endpoint:.init(host:args[1],bridge:args[2]))
        do {
            let cards = try await session.cards()
            func unique(_ name:String) throws -> String {
                let ids = cards.filter { $0["name"].display.hasPrefix(name) && $0["accessible"].bool == true }.compactMap { $0["id"].string }
                guard ids.count == 1 else { throw RemoteConnectionError.invalid("Expected one accessible \(name)") }
                return ids[0]
            }
            let cancel = args[3]=="--cancel"
            let details = try await session.review(reference:unique("WiWi"),target:cancel ? "none" : unique("ADVA Time Card X1"),seconds:cancel ? 60 : 120, initialize:false)
            print(details)
            try await session.start()
            for i in 0..<160 {
                try await Task.sleep(nanoseconds:1_000_000_000)
                do {
                    guard let r = try await session.poll(stop:cancel && i>=4) else { continue }
                    if i%10==0 { print(r.Elapsed,r.Edges,r.PtmPairs,r.Pulses,r.Fixes); fflush(stdout) }
                    if r.Finished {
                        try JSONEncoder().encode(r).write(to:URL(fileURLWithPath:"mac-result.json"))
                        try r.csv.write(toFile:"mac-phase.csv",atomically:true,encoding:.utf8)
                        guard !cancel, r.Traces.allSatisfy({$0.CorrectionPpm != nil}) else { throw RemoteConnectionError.invalid(r.State) }
                        print("PASS X1 PTM and GNSS1"); await session.close(); return
                    }
                } catch is CancellationError where cancel { print("PASS calibration cancelled"); await session.close(); return }
            }
            throw RemoteConnectionError.invalid("Timed out")
        } catch { await session.close(); throw error }
    }
}
