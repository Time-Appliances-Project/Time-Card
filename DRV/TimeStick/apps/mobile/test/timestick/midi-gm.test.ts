import { describe, expect, it } from 'vitest';
import golden from './fixtures/golden-gm.json';
import { grandmasterRaw, grandmasterTelemetry, validGrandmasterRecord } from '../../../../packages/timestick-client/gm-wire';
import { checkedSysex, put, telemetry, timingReply } from '../../../../packages/timestick-client/wire';
import { midiGrandmaster } from '../../src/features/timestick/midi-gm-data';
import { midiDashboard, savedMIDIDashboard } from '../../src/features/timestick/midi-data';
import { midiSession } from '../../src/features/timestick/midi-session';
import type { MIDITimingStatus } from '../../src/features/timestick/native';

const bytes = (hex: string) => Uint8Array.from(hex.match(/../g)!, pair => parseInt(pair, 16));
const raw = () => bytes(golden.rawHex);
const record = () => grandmasterTelemetry(bytes(golden.sysexHex))!;
const live = (): MIDITimingStatus => ({ connected: true, receiving: true, frames: 1, records: [], commandsSupported: true,
  controlAgeSeconds: 0.1, commandPortAvailable: true, control: { sequence: 1, operation: 1, result: 0, phase: 0,
    generation: 0, error: 0, remainingSeconds: 0, nominalAndBuffersRestored: true, armed: false,
    profile: 'HardwareGM', hardwareGrandmasterSupported: true, domain: 42, maximumDurationSeconds: 60 },
  grandmaster: { latest: record(), snapshots: [record()], uniqueSnapshots: 1, repeatedSnapshots: 0, droppedSnapshots: 0, ageSeconds: 0.1 } });

describe('independent hardware grandmaster telemetry', () => {
  it('matches the actual firmware serializer golden frame without inventing follower measurements', () => {
    const row = record();
    expect(row).toMatchObject({ kind: 'grandmaster', profile: 'HardwareGM', mac: golden.expected.mac,
      syncSequence: golden.expected.syncSequence, delaySequence: golden.expected.delayRequestSequence,
      t1: { seconds: '100', nanoseconds: 1000000 }, t4: { seconds: '100', nanoseconds: 1500000 },
      syncTimestampCount: 1, delayRequestTimestampCount: 1, rawPayloadHex: golden.rawHex });
    expect(validGrandmasterRecord(row)).toBe(true);
    expect(telemetry(bytes(golden.sysexHex))).toBeNull();
    expect(midiDashboard(live()).samples).toEqual([]);
    for (const key of ['t2', 't3', 'offsetNanoseconds', 'meanPathDelayNanoseconds', 'acknowledgedCorrectionPPB']) expect(row).not.toHaveProperty(key);
  });
  it('accepts T1 and T4 independently and requires absent slots to be zero', () => {
    for (const [removeFlag, sequenceAt, stampAt] of [[4, 26, 30], [8, 28, 40]]) {
      const b = raw(); b[10] &= ~removeFlag; b.fill(0, sequenceAt, sequenceAt + 2); b.fill(0, stampAt, stampAt + 10);
      expect(grandmasterRaw(b)).not.toBeNull();
      b[stampAt] = 1; expect(grandmasterRaw(b)).toBeNull();
    }
    const heartbeat = raw(); heartbeat[10] = 0; heartbeat.fill(0, 16, 50); heartbeat.fill(0, 50, 74);
    expect(grandmasterRaw(heartbeat)?.hardwareTimestampClaims).toBe(false);
  });
  it('rejects CRC, version, profile, reserved, count and timestamp errors', () => {
    const corrupt = bytes(golden.sysexHex); corrupt[7] ^= 1; expect(grandmasterTelemetry(corrupt)).toBeNull();
    const version = bytes(golden.sysexHex); version[5] = 4; expect(grandmasterTelemetry(version)).toBeNull();
    for (const [at, value] of [[10, 16], [74, 3], [75, 1], [82, 2], [83, 2], [84, 1]]) {
      const b = raw(); b[at] = value; expect(grandmasterTelemetry(checkedSysex(3, 0x22, b))).toBeNull();
    }
    for (const at of [22, 36, 46]) { const b = raw(); put(b, at, 1e9); expect(grandmasterRaw(b)).toBeNull(); }
    for (const at of [12, 50, 58]) { const b = raw(); put(b, at, 0); expect(grandmasterRaw(b)).toBeNull(); }
  });
  it('rejects JSON labels or counters that disagree with raw captured bytes', () => {
    for (const change of [{ t1: { seconds: '100', nanoseconds: 1 } }, { syncTimestampCount: 99 }, { generation: 2 },
      { hardwareTimestampClaims: false }, { t2: { seconds: '100', nanoseconds: 0 } }, { offsetNanoseconds: 0 }]) {
      expect(validGrandmasterRecord({ ...record(), ...change })).toBe(false);
    }
    expect(midiGrandmaster({ ...live(), grandmaster: { ...live().grandmaster!, latest: { ...record(), generation: 2 }, snapshots: [] } }).latest).toBeUndefined();
  });
  it('restores raw GM recordings without enabling controls, live status or offset plots', () => {
    const saved = savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'hardware', firmwareRole: 'HardwareGM',
      sessionID: 'test', samples: [], grandmasterRecords: [record()] }));
    expect(saved).toMatchObject({ connected: false, receiving: false, commandsSupported: false });
    expect(saved.control).toBeUndefined(); expect(midiGrandmaster(saved).fresh).toBe(false);
    expect(midiGrandmaster(saved).latest?.t4).toEqual(record().t4); expect(midiDashboard(saved).samples).toEqual([]);
    expect(() => savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'hardware', firmwareRole: 'HardwareGM',
      sessionID: 'test', grandmasterRecords: [{ ...record(), delaySequence: 2 }] }))).toThrow();
  });
  it('retains both role histories in a mixed session without restoring active controls', () => {
    const t = { seconds: '100', nanoseconds: 0 };
    const follower = { kind: 'exchange', mac: 'cc:47:92:00:0d:d8', flags: 31, hardwareTimestampClaims: true,
      sequence: 2, domain: 42, generation: 2, syncSequence: 1, delaySequence: 10, t1: t, t2: t, t3: t, t4: t,
      relativeSeconds: 0, offsetNanoseconds: 0, meanPathDelayNanoseconds: 0, acknowledgedCorrectionPPB: 0 };
    const saved = savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'hardware', firmwareRole: 'DualRole',
      sessionID: 'dual', samples: [follower], grandmasterRecords: [record()] }));
    expect(saved.recordedRoles).toEqual(['follower', 'grandmaster']);
    expect(saved.exchanges?.[0].generation).toBe(2); expect(saved.grandmaster?.snapshots[0].generation).toBe(1);
    expect(saved.control).toBeUndefined(); expect(saved.commandsSupported).toBe(false);
    expect(midiDashboard(saved).samples).toHaveLength(1); expect(midiGrandmaster(saved).rows).toHaveLength(1);
    expect(midiDashboard(saved).live).toBe(false); expect(midiGrandmaster(saved).fresh).toBe(false);
  });
  it('enables the GM Start action only for an explicitly negotiated fresh supported role', () => {
    expect(midiSession(live())).toMatchObject({ grandmaster: true, ready: true, active: false });
    for (const control of [{ ...live().control!, hardwareGrandmasterSupported: false }, { ...live().control!, hardwareGrandmasterSupported: undefined },
      { ...live().control!, profile: 'Other' }]) expect(midiSession({ ...live(), control }).ready).toBe(false);
    expect(midiSession({ ...live(), controlAgeSeconds: 3 }).ready).toBe(false);
    // Current firmware supports arbitrary PTP domains and explicitly negotiated GM roles.
    const nonDefault = raw(); nonDefault[11] = 1;
    expect(grandmasterTelemetry(checkedSysex(3, 0x22, nonDefault))?.domain).toBe(1);
    const ack = new Uint8Array(32); ack[8] = 1; ack[11] = 2; ack[28] = 42; ack[29] = 15; ack.set(bytes('cc4792000dd8'), 22);
    expect(timingReply(checkedSysex(3, 0x21, ack))?.control).toMatchObject({
      profile:'HardwareGM', hardwareGrandmasterSupported:true, supportedRoles:['grandmaster']
    });
    ack[29] = 7; // follower-only capabilities are not a valid GM negotiation
    expect(timingReply(checkedSysex(3, 0x21, ack))).toBeNull();
  });
  it('restores omitted grandmaster counts from old and corrected exports', () => {
    const report = { schemaVersion: 1, source: 'hardware', firmwareRole: 'DualRole', sessionID: 'trimmed',
      samples: [], grandmasterRecords: [record()], uniqueGrandmasterSnapshots: 7435, grandmaster: { droppedSnapshots: 0 } };
    for (const droppedSnapshots of [0, 7434]) {
      const saved = savedMIDIDashboard(JSON.stringify({ ...report, grandmaster: { droppedSnapshots } }));
      expect(saved.grandmaster).toMatchObject({ uniqueSnapshots: 7435, droppedSnapshots: 7434 });
      expect(saved.commandsSupported).toBe(false);
    }
    for (const uniqueGrandmasterSnapshots of [-1, 0, 1.5, '7435', null]) {
      expect(() => savedMIDIDashboard(JSON.stringify({ ...report, uniqueGrandmasterSnapshots }))).toThrow('retention counts');
    }
  });
});
