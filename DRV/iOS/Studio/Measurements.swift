// SPDX-License-Identifier: BSD-3-Clause
import Foundation

struct PacketSummary: Codable {
    let domain: Int
    let source: String
    let streams, sync, paired, missing, requests, responses, announces: Int
    let period: Double
}

enum PacketReader {
    private struct Stream {
        var arrival:[Int64] = []
        var pending:Set<Int> = []
        var paired=0, missing=0, announces=0
    }

    // Classic Ethernet pcap, PTP v2 over layer 2 or UDP/IPv4. Never interpolate packets.
    static func read(_ data:Data) throws -> (PacketSummary,[Point]) {
        let malformed = StudioIssue("Use a classic Ethernet pcap with PTP v2 Sync messages.")
        guard data.count >= 24 && data.count <= 8_000_000 else { throw malformed }
        let b = [UInt8](data)
        let magic = Array(b.prefix(4))
        let little = magic == [212,195,178,161] || magic == [77,60,178,161]
        let nanos = magic == [77,60,178,161] || magic == [161,178,60,77]
        guard little || nanos || magic == [161,178,195,212] else { throw malformed }
        func u32(_ i:Int) -> Int {
            var v=0
            for j in 0..<4 { v = v*256+Int(b[i+(little ? 3-j : j)]) }
            return v
        }
        func be(_ i:Int) -> Int { Int(b[i])*256+Int(b[i+1]) }
        guard u32(20)&0xffff == 1 else { throw malformed }
        var index=24
        var streams=[String:Stream]()
        var requests=[Int:Int](),responses=[Int:Int]()
        while index < b.count {
            guard b.count-index >= 16 else { throw malformed }
            let start=index+16, end=start+u32(index+8)
            guard end<=b.count else { throw malformed }
            let subseconds=u32(index+4)
            guard subseconds < (nanos ? 1_000_000_000 : 1_000_000) else { throw malformed }
            let timestamp=Int64(u32(index))*1_000_000_000+Int64(subseconds)*(nanos ? 1 : 1000)
            index=end
            guard start+14<=end else { continue }
            var pos=start+14
            var proto=be(start+12)
            while (proto == 0x8100 || proto == 0x88a8) && pos+4 <= end {
                proto=be(pos+2)
                pos+=4
            }
            if proto==0x0800 {
                guard pos+20<=end, b[pos]>>4==4, b[pos+9]==17,be(pos+6)&0x3fff == 0 else { continue }
                let ihl=Int(b[pos]&15)*4
                guard ihl>=20, pos+ihl+8<=end, [319,320].contains(be(pos+ihl+2)) else { continue }
                pos+=ihl+8
            } else if proto != 0x88f7 { continue }
            guard pos+34<=end, b[pos+1]&15==2, be(pos+2)>=34, pos+be(pos+2)<=end else { continue }
            let type=b[pos]&15,domain=Int(b[pos+4]),seq=be(pos+30)
            if type==1 { requests[domain,default:0]+=1;continue }
            if type==9 { responses[domain,default:0]+=1;continue }
            guard type==0 || type==8 || type==11 else { continue }
            let identity = b[pos+20..<pos+30].map { String(format:"%02x",$0) }.joined()
            let key="\(domain)/"+identity
            guard streams.count<128 || streams[key] != nil else { throw malformed }
            switch type {
            case 0:
                if b[pos+6]&2 != 0 {
                    if !streams[key,default:Stream()].pending.insert(seq).inserted {
                        streams[key,default:Stream()].missing+=1
                    }
                }
                streams[key,default:Stream()].arrival.append(timestamp)
            case 8:
                if streams[key,default:Stream()].pending.remove(seq) != nil {
                    streams[key,default:Stream()].paired+=1
                }
            default: streams[key,default:Stream()].announces+=1
            }
        }
        guard let (key,chosen)=streams.max(by:{$0.value.arrival.count < $1.value.arrival.count}),
            chosen.arrival.count>=3,let first=chosen.arrival.first,
            let domain=Int(key.split(separator:"/")[0]) else { throw malformed }
        let gaps=zip(chosen.arrival,chosen.arrival.dropFirst()).map { $1-$0 }
        guard gaps.allSatisfy({$0>0}) else { throw StudioIssue("Sync arrival timestamps must increase.") }
        let ordered=gaps.sorted()
        let period=(Double(ordered[(ordered.count-1)/2])+Double(ordered[ordered.count/2]))/2
        let details=PacketSummary(domain:domain,source:String(key.split(separator:"/")[1]),
            streams:streams.values.filter{!$0.arrival.isEmpty}.count,sync:chosen.arrival.count,
            paired:chosen.paired,missing:chosen.pending.count+chosen.missing,
            requests:requests[domain] ?? 0,responses:responses[domain] ?? 0,
            announces:chosen.announces,period:period)
        let trace=gaps.indices.suffix(10000).map { i in
            Point(time:Double(chosen.arrival[i+1]-first)/1e9,ns:Double(gaps[i])-period)
        }
        return (details,trace)
    }
}

struct Stability:Identifiable {
    let id:Int
    let tau, mtie, adev:Double
    static func measure(_ trace:[Point]) -> [Self] {
        guard trace.count>=5,let first=trace.first,let last=trace.last else { return [] }
        let step=(last.time-first.time)/Double(trace.count-1)
        guard step>0, zip(trace,trace.dropFirst()).allSatisfy({abs(($1.time-$0.time)/step-1)<0.02})
        else { return [] }
        var result:[Self]=[]
        var m=1
        while m*2 < trace.count {
            var lo=[Int](), hi=[Int](), ls=0, hs=0
            var maximum=0.0, sum=0.0
            for i in trace.indices {
                while ls < lo.count && lo[ls]<i-m { ls+=1 }
                while hs < hi.count && hi[hs]<i-m { hs+=1 }
                while lo.count>ls && trace[lo.last!].ns>=trace[i].ns { lo.removeLast() }
                while hi.count>hs && trace[hi.last!].ns<=trace[i].ns { hi.removeLast() }
                lo.append(i); hi.append(i)
                if i>=m { maximum=max(maximum,trace[hi[hs]].ns-trace[lo[ls]].ns) }
                if i>=2*m { sum+=pow(trace[i].ns-2*trace[i-m].ns+trace[i-2*m].ns,2) }
            }
            let tau=Double(m)*step
            result.append(Self(id:m,tau:tau,mtie:maximum,adev:sqrt(sum/(2*Double(trace.count-2*m)))*1e-9/tau))
            m*=2
        }
        return result
    }
}
