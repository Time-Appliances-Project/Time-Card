/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation

@main enum ReceiverLiveTests {
    static func put(_ n: UInt32, _ p: inout [UInt8], _ i: Int) { for j in 0..<4 { p[i+j] = UInt8(truncatingIfNeeded: n >> (j*8)) } }
    static func frame(_ cls: UInt8, _ id: UInt8, _ p: [UInt8]) -> TimeCardUBXFrame {
        TimeCardUBXFrame.parseFrames(from: ReceiverWire.packet(cls, id, p)).first!
    }
    static func main() {
        func textField(_ text: String, _ length: Int) -> [UInt8] {
            let data = Array(text.utf8); return data + [UInt8](repeating: 0, count: length - data.count)
        }
        let versionPayload = textField("EXT CORE 1.00", 30) + textField("00190000", 10)
            + textField("FWVER=TIM 2.20", 30) + textField("PROTVER=29.20", 30) + textField("MOD=ZED-F9T", 30)
        let version = frame(10, 4, versionPayload)
        let identity = ReceiverIdentity(frame: version)!
        precondition(identity.module == "ZED-F9T" && identity.supportsF9Configuration)
        precondition(version.summary.contains("TIM 2.20") && version.summary.contains("PROTVER=29.20"))
        precondition(ReceiverIdentity(frame: frame(10, 4, Array(versionPayload.prefix(40))))?.supportsF9Configuration == false)
        precondition(ReceiverIdentity(frame: frame(10, 4, Array(versionPayload.dropLast()))) == nil)
        var p = [UInt8](repeating: 0, count: 28)
        put(1201, &p, 0); put(81_000_000, &p, 16); put(1100, &p, 20); p[25] = 1
        let tim = frame(13, 4, p), survey = ReceiverSurvey(frame: tim)!
        precondition(survey.source == "TIM-SVIN" && survey.active && !survey.valid)
        precondition(survey.duration == 1201 && survey.observations == 1100 && survey.accuracyMeters == 9)
        precondition(tim.messageName == "TIM-SVIN" && tim.summary.contains("1100 observations"))
        var nav = [UInt8](repeating: 0, count: 40)
        put(42, &nav, 8); put(999999, &nav, 12); put(12345, &nav, 28); put(41, &nav, 32); nav[36] = 1
        let navFrame = frame(1, 0x3b, nav), legacy = ReceiverSurvey(frame: navFrame)!
        precondition(legacy.valid && !legacy.active && legacy.observations == 41 && legacy.accuracyMeters == 1.2345)
        precondition(navFrame.summary.contains("41 obs"), "ECEF X must not be decoded as observation count")
        nav[0] = 1; precondition(ReceiverSurvey(frame: frame(1, 0x3b, nav)) == nil)
        p[25] = 2; precondition(ReceiverSurvey(frame: frame(13, 4, p)) == nil)
        var rf = [UInt8](repeating: 0, count: 52); rf[1] = 2; rf[6] = 2; rf[7] = 1; rf[20] = 13
        rf[28] = 1; rf[29] = 3; rf[30] = 4; rf[31] = 0; rf[44] = 250
        let blocks = ReceiverRFBlock.decode(frame(10, 0x38, rf))!
        precondition(blocks.count == 2 && blocks[0].antennaText == "OK" && blocks[0].indicator == 13)
        precondition(blocks[1].jammingText == "Critical" && blocks[1].antennaText == "Open circuit")
        rf[0] = 1; precondition(ReceiverRFBlock.decode(frame(10, 0x38, rf)) == nil)
        var cfg: [UInt8] = [1, 0, 0, 0]
        for (key,value) in zip(ReceiverWire.surveyKeys, [UInt32(1),1200,90000]) {
            cfg += (0..<4).map { UInt8(truncatingIfNeeded: key >> ($0*8)) }
            cfg += (0..<(key == 0x20030001 ? 1 : 4)).map { UInt8(truncatingIfNeeded: value >> ($0*8)) }
        }
        let configuration = ReceiverSurveyConfiguration(frame: frame(6, 0x8b, cfg))!
        precondition(configuration.mode == 1 && configuration.minimumSeconds == 1200 && configuration.accuracyLimitMeters == 9)
        let cfgFrame = frame(6, 0x8b, cfg)
        for metadata in [version, cfgFrame] {
            let key = UInt16(metadata.messageClass) << 8 | UInt16(metadata.messageID)
            var metadataState = LiveReceiverState()
            precondition(metadataState.metadataRefreshDue(key, at: 10))
            metadataState.ingest(metadata, at: 10)
            precondition(!metadataState.metadataRefreshDue(key, at: 29.99))
            precondition(metadataState.metadataRefreshDue(key, at: 30))
            precondition(metadataState.frame(key, at: 30) != nil, "Refresh before expiry")
            precondition(metadataState.frame(key, at: 45.01) == nil, "Failed refresh still expires")
            metadataState.ingest(metadata, at: 31)
            precondition(metadataState.frame(key, at: 46) != nil, "New reply extends metadata, not old data")
        }
        let query = TimeCardUBXFrame.parseFrames(from: ReceiverWire.surveyQuery).first!
        precondition(query.checksumValid && query.messageClass == 6 && query.messageID == 0x8b && query.payload.prefix(4) == [0,0,0,0])
        cfg[1] = 2; precondition(ReceiverSurveyConfiguration(frame: frame(6, 0x8b, cfg)) == nil)
        for n in 0..<80 {
            let bytes = [UInt8](repeating: 0xff, count: n)
            precondition(ReceiverSurvey(frame: frame(13, 4, bytes)) == nil)
            precondition(ReceiverSurvey(frame: frame(1, 0x3b, bytes)) == nil)
            precondition(ReceiverRFBlock.decode(frame(10, 0x38, bytes)) == nil)
            precondition(ReceiverSurveyConfiguration(frame: frame(6, 0x8b, bytes)) == nil)
        }
        var live = LiveReceiverState(); live.ingest(tim, at: 10)
        precondition(live.survey(at: 13) != nil && live.survey(at: 13.01) == nil && live.survey(at: 9) == nil && live.survey(at: .nan) == nil)
        let wire = ReceiverWire.packet(13, 4, tim.payload)
        for split in 0...wire.count {
            var capture = ReceiverAcquisitionState()
            capture.ingest(Array(wire.prefix(split)), lineStatus: 0, at: 10)
            capture.ingest(Array(wire.dropFirst(split)), lineStatus: 0, at: 10)
            precondition(capture.live.survey(at: 10) != nil)
            capture.ingest([], lineStatus: 2, at: 11)
            precondition(capture.live.survey(at: 11) == nil && capture.uartErrors == 1 && !capture.assessment(at: 11).qualified)
            capture.ingest(wire, lineStatus: 0, at: 12)
            precondition(capture.live.survey(at: 12) != nil)
        }
        var corrupt = wire; corrupt[corrupt.count-1] ^= 1
        var capture = ReceiverAcquisitionState(); capture.ingest(wire, lineStatus: 0, at: 10)
        capture.ingest(corrupt, lineStatus: 0, at: 11)
        precondition(capture.badFrames == 1 && capture.live.survey(at: 11) == nil)
        for _ in 0..<300 { capture.ingest(wire, lineStatus: 0, at: 12) }
        precondition(capture.events.count == 200 && capture.live.entries.count == 1)
        print("Live receiver tests passed: survey variants, units, RF blocks, config readback, freshness, corruption, recovery and bounded retention.")
    }
}
