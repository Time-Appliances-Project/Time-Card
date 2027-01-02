#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation

/// The app pins the entire companion. Only its timing prefix is a signed slot.
enum EthernetStartup {
    typealias B = TSFactoryBytes
    typealias Layout = TimeStickFactoryImage
    static let timing = "bde93def7272fb5835b8e7b80901c1af37d8db00aa71a8e38a8150471409caf1"
    static let digest = "c67fcbba24625daead2620454c69921d1ee79af6e887847a440a0fc0a9ddccbd"
    static let size = 99436, area = 0x160000..<0x186000
    static func folder(_ attempt: String, base: URL) throws -> URL {
        try B.require(attempt.utf8.count == 32 && attempt.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }, "Invalid installation identifier.")
        return base.appendingPathComponent("TimeStickSetup", isDirectory: true)
            .appendingPathComponent("startup-" + attempt, isDirectory: true)
    }

    static func receipt(serial: String, mac: String, attempt: String, base: URL) throws -> [String: Any] {
        let dir = try folder(attempt, base: base)
        let data = try Data(contentsOf: dir.appendingPathComponent("result.json"))
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              result["attempt"] as? String == attempt, result["serial"] as? String == serial,
              result["mac"] as? String == mac, result["companionSHA256"] as? String == digest,
              result["state"] as? String == "awaiting-reconnect", result["flashVerified"] as? Bool == true,
              result["backupSaved"] as? Bool == true, result["completionUncertain"] as? Bool == false,
              try B.sha(Data(contentsOf: dir.appendingPathComponent("before.bin"))) == result["baselineSHA256"] as? String
        else { throw TimeStickFactoryError("No verified readback for this operation. Check the setup report.") }
        return result
    }

    static func download() async throws -> Data {
        let url = "https://api.ispcs.app/v1/timestick/firmware/releases/" + timing + "/startup"
        let response = try await TimeStickFirmwareDownload().fetch(url: url, kind: "package")
        guard let raw = response["bytesBase64"] as? String, let bytes = Data(base64Encoded:raw) else {
            throw TimeStickFactoryError("Missing Ethernet firmware.")
        }
        try validate(bytes)
        return bytes
    }

    private final class DownloadResult: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, Error>?
    }
    // Never block the UI thread or an async executor during the precommit check.
    static func fetchOnInstallerQueue() throws -> Data {
        let box = DownloadResult()
        let request = Task.detached {
            defer { box.done.signal() }
            do { box.result = .success(try await download()) }
            catch { box.result = .failure(error) }
        }
        guard box.done.wait(timeout: .now()+125) == .success, let value = box.result else {
            request.cancel()
            throw TimeStickFactoryError("Ethernet startup download timed out.")
        }
        return try value.get()
    }

    static func validate(_ bytes: Data) throws {
        try B.require(bytes.count == size + 20 + area.count && B.sha(bytes) == digest &&
                      B.sha(bytes.prefix(size)) == timing, "Invalid Ethernet startup package.")
    }

    static func prepare(_ flash: Data, _ bytes: Data) throws -> (Data, Data) {
        try validate(bytes)
        try B.require(flash.count == Layout.size &&
                      B.sha(flash.prefix(4096)) == "6e3968915e66d29ab84cda404a10d79d1d3ed22841414b03357508b074f23ee0" &&
                      B.sha(B.slice(flash,4096..<8192)) == "bdf1ddb1850125d3eb63515fcc354c3723d523e3438bce71cfda58e366baf8ea" &&
                      B.slice(flash,8192..<8204) == Data(repeating:0,count:10) + Data([255,255]), "Unexpected startup layout.")
        let old = try Layout.header(flash)
        try B.require(try old[0].hash == "9852d8929a759c7c580cce27f461759086d897cc77d096d1c0eba5778e6a208b" &&
                      old[1].hash == "f40b77d0a035eef91b29db52104bcb1275eedde8f30b375bc3d106a48089cb8e" &&
                      old.suffix(2) == Layout.factory.suffix(2) && Layout.header(flash,at:4096) == Layout.factory,
                      "Unexpected recovery or factory fallback.")
        var records = [UInt64:Data]()
        for a in stride(from:0x50000,to:0x52000,by:128) {
            let r = B.slice(flash,a..<a+128)
            if r.allSatisfy({ $0 == 255 }) { continue }
            let sequence = B.read(r,8,8)
            try B.require(sequence != 0 && records[sequence] == nil && r.prefix(8) == Data("TSTKAB02".utf8) &&
                          B.read(r,124,4) == 0 && r[100..<124].allSatisfy({ $0 == 255 }) &&
                          B.read(r,96,4) == B.crc32(r.prefix(96)), "Invalid boot journal.")
            records[sequence] = r
        }
        guard let sequence = records.keys.max(), let r = records[sequence] else { throw TimeStickFactoryError("Missing boot record.") }
        let auth = B.slice(bytes,16..<size-0x18000), image = B.slice(bytes,size-0x18000..<size)
        try B.require(r[16] == 4 && r[17] < 2 && B.read(r,18,2) == 255 && B.read(r,20,8) == 72 &&
                      r[60..<92].allSatisfy({ $0 == 0 }) && B.sha(image) == B.slice(r,28..<60).map { String(format:"%02x",$0) }.joined(),
                      "Enter recovery from confirmed firmware 80.4 first.")
        let base = 0x60000 + 0x20000 * Int(r[17])
        let h = B.slice(flash,base+0x19000..<base+0x19100)
        try B.require(B.slice(flash,base..<base+image.count) == image &&
                      B.slice(flash,base+0x18000..<base+0x18000+auth.count) == auth &&
                      h.prefix(8) == Data("TSTKUP01".utf8) && B.read(h,252,4) == 0 &&
                      B.read(h,100,4) == B.crc32(h.prefix(100)) && h[104..<252].allSatisfy({ $0 == 255 }),
                      "Timing slot authorization failed.")
        try B.require(B.read(h,72,4) == 72 && B.read(h,76,4) == 0x18000 && B.read(h,80,4) > 0 &&
                      B.slice(h,24..<40) == B.hex("c4c76ae00e0e459ba010dc603f378482") &&
                      B.slice(h,40..<72) == B.slice(r,28..<60) && B.read(h,96,2) == auth.count-384 &&
                      B.read(h,98,2) == 384, "Timing slot metadata failed.")
        try B.require(flash[area].allSatisfy({ $0 == 255 }), "Staging area is occupied. Do not repeat installation.")
        var staged = flash
        staged.replaceSubrange(area, with: bytes.suffix(area.count))
        var target = staged
        target.replaceSubrange(0..<20, with: bytes[size..<size+20])
        try B.require(try Layout.header(target).suffix(2) == old.suffix(2) && Layout.header(target,at:4096) == Layout.factory,
                      "Startup header failed verification.")
        return (staged,target)
    }

    static func install(_ port: TimeStickFactoryPort, _ bundle: Data, _ record: TimeStickFactoryRecord,
                        check: () throws -> Void, recheck: () throws -> Data) throws {
        try record.stage("backup", "Comparing two full flash backups...", 10)
        let original = try port.readFlash(0,Layout.size)
        try B.require(try port.readFlash(0,Layout.size) == original, "Backup reads disagree.")
        let (staged,target) = try prepare(original,bundle)
        let file = record.directory.appendingPathComponent("before.bin")
        try TimeStickFactoryRecord.durable(original,to:file)
        try B.require(try Data(contentsOf:file) == original, "Backup verification failed.")
        try record.set(["serial":port.device.serial,"mac":port.device.mac,"companionSHA256":digest,
                        "baselineSHA256":B.sha(original),"targetSHA256":B.sha(target),"backupSaved":true])
        let blank = Data(repeating:255,count:256)
        func write(_ address: Int, _ page: Data, previous: Data? = nil) throws {
            let expected = previous ?? blank
            try B.require(try (area.contains(address) || (0..<4096).contains(address)) &&
                          port.readFlash(address,256) == expected, "Unexpected programming page.")
            try record.beforeMutation("page-intent",address,page)
            try port.program(address,page)
            let actual = try port.readFlash(address,256)
            try B.require(actual == Data(zip(expected,page).map { $0 & $1 }), "Page readback failed.")
            try record.verifiedMutation(address)
        }
        try port.romGuard()
        try B.require(try port.readFlash(0,Layout.size) == original, "Flash changed before staging.")
        for a in stride(from:area.lowerBound,to:area.upperBound,by:4096) {
            try check()
            let sector = B.slice(staged,a..<a+4096)
            if sector.allSatisfy({ $0 == 255 }) { continue }
            try port.romGuard()
            try record.stage("staging","Staging Ethernet and recovery...",20+55*(a-area.lowerBound)/area.count)
            try port.beginWrites()
            for off in stride(from:0,to:4096,by:256) {
                let page = B.slice(sector,off..<off+256)
                if page != blank { try write(a+off,page) }
            }
            try port.finishWrites()
            try B.require(try port.readFlash(a,4096) == sector, "Sector readback failed.")
        }
        try record.stage("checking","Verifying staging and release availability...",80)
        try B.require(try port.readFlash(0,Layout.size) == staged && recheck() == bundle,
                      "Staging or publication changed. The original startup header is intact.")
        try check()
        try port.romGuard()
        try B.require(try port.readFlash(0,8192) == original.prefix(8192), "Startup headers changed.")
        try record.stage("activating","Activating Ethernet startup. Keep USB connected.",88)
        try port.beginWrites()
        try record.beforeMutation("erase-intent",0)
        try port.erase(0)
        try B.require(try port.readFlash(0,4096) == Data(repeating:255,count:4096), "Primary erase failed.")
        try record.verifiedMutation(0)
        var unmarked = Data(target.prefix(4096))
        unmarked[36] = 255
        for off in stride(from:3840,through:0,by:-256) {
            try write(off,B.slice(unmarked,off..<off+256))
        }
        try B.require(try port.readFlash(0,8192) == unmarked + original[4096..<8192], "Unmarked header failed verification.")
        var marker = blank
        marker[36] = 0xa5
        try write(0,marker,previous:unmarked.prefix(256))
        try port.finishWrites()
        try port.romGuard()
        try record.stage("verifying","Verifying flash and both timing slots...",96)
        try B.require(try port.readFlash(0,Layout.size) == target, "Final readback failed. Do not repeat installation.")
        try record.set(["state":"awaiting-reconnect","flashVerified":true,"progress":100,
                        "message":"Startup readback verified. Cold boot verification is still required."])
    }
}
#endif
