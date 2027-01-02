import { describe, expect, it } from 'vitest';
import { midiDashboard, midiStamp } from '../../src/features/timestick/midi-data';
import type { MIDITimingRecord, MIDITimingStatus } from '../../src/features/timestick/native';
const stamp = { seconds: '281474976710655', nanoseconds: 999999999 };
const point = (seconds = 0): MIDITimingRecord => ({ sequence: 200, mac: 'cc:47:92:00:0f:52', kind: 'exchange',
  domain: 42, flags: 31, generation: 1, syncSequence: 2, delaySequence: 16384, hardwareTimestampClaims: true,
  t1: stamp, t2: stamp, t3: { ...stamp, nanoseconds: seconds }, t4: stamp,
  relativeSeconds: seconds, offsetNanoseconds: -2.5, meanPathDelayNanoseconds: 6.5, acknowledgedCorrectionPPB: 100 });
const status = (rows: MIDITimingRecord[], age = 0): MIDITimingStatus => ({ connected: true, receiving: true,
  frames: 200, records: [point()], exchanges: rows, lastMeasurementAgeSeconds: age, commandsSupported: false });
describe('USB timing dashboard', () => {
  it('preserves the full 48-bit timestamp without floating point conversion', () => {
    expect(midiStamp(stamp)).toBe('281474976710655.999999999');
    expect(midiStamp({ ...stamp, seconds: '281474976710656' })).toBeNull();
    expect(midiStamp({ ...stamp, nanoseconds: 1e9 })).toBeNull();
  });
  it('deduplicates repeated exchanges and never claims lock', () => {
    const model = midiDashboard(status([point(), point(), point(1)]));
    expect(model.samples).toHaveLength(2); expect(model.samples.every(x => x.state === 'acquiring')).toBe(true);
    expect(model.exchange?.t1).toBe('281474976710655.999999999'); expect(model.live).toBe(true);
  });
  it('retains the last measurement but does not call repeated telemetry fresh PTP', () => {
    const model = midiDashboard(status([point()], 3));
    expect(model.samples).toHaveLength(1); expect(model.live).toBe(false);
    const done = status([point()]); done.records = [{ ...point(), kind: 'heartbeat', flags: 0 }];
    expect(midiDashboard(done).live).toBe(false);
  });
  it('does not graph incomplete or nonfinite data as a zero', () => {
    expect(midiDashboard(status([{ ...point(), t2: undefined }, { ...point(), offsetNanoseconds: NaN }])).samples).toEqual([]);
    expect(midiDashboard(null).exchange).toBeNull();
  });
});

// A recording must never resurrect controls or a LIVE indicator.
describe('saved hardware sessions', () => {
  it('restores graphs without live device state', async () => {
    const { savedMIDIDashboard } = await import('../../src/features/timestick/midi-data');
    const value = savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'hardware', sessionID: 'saved', samples: [point()] }));
    expect(value.connected).toBe(false); expect(value.commandsSupported).toBe(false);
    expect(midiDashboard(value).live).toBe(false); expect(midiDashboard(value).samples).toHaveLength(1);
  });
  it('rejects synthetic, corrupt and incomplete records', async () => {
    const { savedMIDIDashboard } = await import('../../src/features/timestick/midi-data');
    for (const samples of [[null], [{ ...point(), t1: undefined }], [{ ...point(), mac: '' }]]) {
      expect(() => savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'hardware', sessionID: 'x', samples }))).toThrow();
    }
    expect(() => savedMIDIDashboard('{')).toThrow();
    expect(() => savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'simulation', sessionID: 'x', samples: [point()] }))).toThrow();
  });
  it('preserves omitted follower counts, including older export trimming', async () => {
    const { savedMIDIDashboard } = await import('../../src/features/timestick/midi-data');
    const report = { schemaVersion: 1, source: 'hardware', sessionID: 'trimmed', samples: [point()], uniqueExchanges: 7, droppedExchanges: 0 };
    expect(savedMIDIDashboard(JSON.stringify(report))).toMatchObject({ uniqueExchanges: 7, droppedExchanges: 6, connected: false });
    for (const uniqueExchanges of [-1, 0, 1.5, '7', Number.MAX_SAFE_INTEGER + 1]) {
      expect(() => savedMIDIDashboard(JSON.stringify({ ...report, uniqueExchanges }))).toThrow('retention counts');
    }
    for (const droppedExchanges of [-1, 0.5, '1', Number.MAX_SAFE_INTEGER]) {
      expect(() => savedMIDIDashboard(JSON.stringify({ ...report, droppedExchanges }))).toThrow('retention counts');
    }
  });
});
