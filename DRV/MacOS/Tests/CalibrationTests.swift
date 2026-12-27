// SPDX-License-Identifier: BSD-3-Clause
import Foundation

private final class Stub: RemoteBridgeTransport, @unchecked Sendable {
    func close() {}
    func request(_ request: RemoteJSON) throws -> RemoteJSON {
        var data: RemoteJSON
        switch request["op"].string {
        case "snapshot":
            data = .object(["service":.string("w"),"features":.array([.string("gnss-calibration-v1")])])
        case "prepare":
            precondition(request["args"].items == [.string("x"),.string("60"),.string("keep")])
            data = .object(["review":.object(["service":.string("w"),"token":.string("single")])])
        case "apply":
            precondition(request["token"].string=="single")
            data = .object(["started":.bool(true)])
        case "calibration-stop": data = .object(["cancelled":.bool(true)])
        default: fatalError("Unexpected request")
        }
        return .object(["ok":.bool(true),"data":data])
    }
}
@main enum CalibrationTests {
    static func main() async throws {
        let link=CalibrationSession(testTransport:Stub())
        do { try await link.start(); fatalError("unreviewed capture") } catch {}
        do { _=try await link.review(reference:"wrong",target:"x",seconds:60,initialize:false); fatalError("card substitution") } catch {}
        _=try await link.review(reference:"w",target:"x",seconds:60,initialize:false)
        try await link.start()
        do { try await link.start(); fatalError("replay") } catch {}
        do { _=try await link.poll(stop:true); fatalError("ignored cancellation") } catch is CancellationError {}
        await link.close()
        if CommandLine.arguments.count>1 {
            for path in CommandLine.arguments.dropFirst() {
                let r=try JSONDecoder().decode(CalibrationReport.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
                try r.validate(duration:r.Seconds,ptm:true)
                precondition(r.csv.split(separator:"\n").count==r.Traces.count*r.Edges+1)
                do { try r.validate(duration:r.Seconds,ptm:false); fatalError("unexpected PTM") } catch {}
                do { try r.validate(duration:0,ptm:true); fatalError("wrong duration") } catch {}
            }
        }
        print("PASS calibration session and report checks")
    }
}
