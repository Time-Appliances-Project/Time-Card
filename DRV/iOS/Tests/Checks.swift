// SPDX-License-Identifier: BSD-3-Clause
import Foundation
@main struct Checks {
    static func main() throws {
        let sample = try Snapshot.demo(at:1800000000).checked()
        precondition(sample.clocks.count == 4 && sample.satellites.count == 23)
        let linear=(0..<64).map { Point(time:Double($0),ns:Double($0)*10+4) }
        let stats=Statistics(linear)
        precondition(stats.median == 319 && abs(stats.slope-10)<1e-9)
        for row in Stability.measure(linear) {
            precondition(row.adev == 0 && row.mtie == Double(row.id)*10)
        }
        let phase = (0..<35).map { Point(time:Double($0),ns:cos(Double($0))*1000) }
        for row in Stability.measure(phase) {
            var worst=0.0
            for i in 0..<(phase.count-row.id) {
                let values=phase[i...i+row.id].map(\.ns)
                worst=max(worst,values.max()!-values.min()!)
            }
            precondition(abs(worst-row.mtie)<1e-9)
        }
        precondition(Stability.measure(Array(linear.prefix(4))).isEmpty)
        for kind in Controller.allCases {
            let simulated=kind.simulate(drift:28,noise:0,gain:0.3,initial:-830)
            precondition(abs(simulated.last!.ns)<0.1)
        }
        for invalid in ["time_s,te_ns\n0,1\n1,nan","x,y\n0,1\n1,2","time_s,te_ns\n1,1\n0,1"] {
            precondition((try? Recording.parse(invalid)) == nil)
        }
        let csv=Recording(id:UUID(),name:"test",created:Date(),points:linear).csv
        let decoded=try Recording.parse(csv)
        precondition(decoded.map(\.ns)==linear.map(\.ns))
        let sampleCode="https://127.0.0.1:9462/v1/snapshot#"+String(repeating:"0",count:64)+"."+String(repeating:"s",count:43)
        let pairing=try Pairing(sampleCode)
        precondition(pairing.address.fragment == nil && pairing.address.user == nil)
        precondition((try? Pairing(sampleCode.replacingOccurrences(of:"https",with:"http"))) == nil)
        precondition((try? Pairing(sampleCode.replacingOccurrences(of:"127.",with:"user@127."))) == nil)
        precondition((try? PacketReader.read(Data(repeating:0,count:128))) == nil)
        print("PASS telemetry validation, statistics, MTIE, ADEV, PI, linear fit, Kalman, CSV and pairing")
        if CommandLine.arguments.count>1 {
            let root=URL(fileURLWithPath:CommandLine.arguments[1])
            let packets=try Data(contentsOf:root.appendingPathComponent("loop.pcap"))
            let (p,series)=try PacketReader.read(packets)
            print("Domain \(p.domain), Sync \(p.sync), paired \(p.paired), missing \(p.missing), requests \(p.requests), responses \(p.responses), period \(p.period) ns")
            precondition(p.domain==73 && p.sync==1552 && p.paired==1552 && p.missing==0)
            precondition(p.requests==396 && p.responses==378 && series.count==1551)
            let phase=try Recording.parse(String(contentsOf:root.appendingPathComponent("phase.csv"),encoding:.utf8))
            let report=Statistics(phase)
            print("Saleae \(phase.count) pairs, median \(report.median) ns, absolute P95 \(report.p95) ns")
            precondition(phase.count==78 && abs(report.p95-80523.94)<0.01)
            precondition((try? PacketReader.read(packets.dropLast())) == nil)
        }
    }
}
