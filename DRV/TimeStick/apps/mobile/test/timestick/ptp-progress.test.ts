import { describe, expect, it } from 'vitest';
import { ptpProgress } from '../../src/features/timestick/ptp-progress';
import type { MIDITimingRecord, MIDITimingStatus } from '../../src/features/timestick/native';
const stamp = { seconds: '100', nanoseconds: 1 };
const point = (n = 1): MIDITimingRecord => ({ sequence: n, kind: 'exchange', mac: 'cc:47:92:00:0f:37', domain: 42,
  flags: 31, generation: 1, syncSequence: n, delaySequence: n + 100, t1: stamp, t2: stamp, t3: { ...stamp, nanoseconds: n }, t4: stamp,
  relativeSeconds: n, receivedAt: `2026-10-30T12:00:${String(n % 60).padStart(2, '0')}Z`, hardwareTimestampClaims: true,
  offsetNanoseconds: -12.5, meanPathDelayNanoseconds: 230, acknowledgedCorrectionPPB: 40 });
const status = (exchanges: MIDITimingRecord[]): MIDITimingStatus => ({ connected: true, receiving: true, frames: 1,
  records: [], exchanges, commandsSupported: true });
describe('PTP progress text', () => {
  it('logs each validated completed exchange once, never a heartbeat or invented lock', () => {
    const input = status([point(), point(), { ...point(2), kind: 'heartbeat' }, { ...point(3), t2: undefined }]);
    const rows = ptpProgress(input);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toContain('offset -12.5 ns  delay 230.0 ns  freq +40.0 ppb');
    expect(rows[0]).not.toMatch(/locked|s2|synchronized/);
    expect(ptpProgress(input)).toEqual(rows);
  });
  it('retains repeated sequence numbers from a new run and bounds output', () => {
    expect(ptpProgress(status([point(), { ...point(2), generation: 2, syncSequence: 1, delaySequence: 101 }]))).toHaveLength(2);
    expect(ptpProgress(status(Array.from({ length: 200 }, (_, n) => point(n + 1))))).toHaveLength(120);
  });
  it('does not turn bad numbers into zero measurements', () => {
    expect(ptpProgress(status([{ ...point(), offsetNanoseconds: NaN }, { ...point(2), acknowledgedCorrectionPPB: Infinity }]))).toEqual([]);
    expect(ptpProgress(null)).toEqual([]);
  });
  it('keeps errors and Stop cleanup evidence, without flooding successful keep-alives', () => {
    const input = status([]), event = { sequence: 1, operation: 3, result: 0, phase: 9, error: 0, generation: 1,
      remainingSeconds: 0, nominalAndBuffersRestored: true, armed: false, profile: 'PI', domain: 42, maximumDurationSeconds: 60 };
    input.controlEvents = [event, event, { ...event, sequence: 2, operation: 4, armed: true, phase: 2 }, { ...event, sequence: 3, result: 5, error: 91 }];
    const rows = ptpProgress(input);
    expect(rows).toHaveLength(2); expect(rows[0]).toContain('STOP acknowledged, hardware idle');
    expect(rows[1]).toContain('status 5, error 91');
  });
  it('explains a link startup timeout surfaced by lease renewal', () => {
    const input = status([]);
    input.controlEvents = [{ sequence: 4, operation: 4, result: 0, phase: 9, error: 2, generation: 2,
      remainingSeconds: 0, nominalAndBuffersRestored: true, armed: false, profile: 'PI', domain: 0, maximumDurationSeconds: 60 }];
    expect(ptpProgress(input)[0]).toContain('Ethernet link unavailable or unsupported speed');
  });
  it('states that a running engine is still awaiting a completed exchange', () => {
    const input = status([]);
    input.controlEvents = [{ sequence: 1, operation: 2, result: 0, phase: 2, error: 0, generation: 2,
      remainingSeconds: 15, nominalAndBuffersRestored: false, armed: true, profile: 'PI', domain: 42, maximumDurationSeconds: 60 }];
    expect(ptpProgress(input)[0]).toContain('PTP engine active, awaiting completed exchange');
  });
  it('does not mislabel a latched local timestamp fault as a rejected command', () => {
    const input = status([]);
    input.controlEvents = [{ sequence: 4, operation: 4, result: 0, phase: 9, error: 41, generation: 2,
      remainingSeconds: 0, nominalAndBuffersRestored: true, armed: false, profile: 'PI', domain: 42, maximumDurationSeconds: 60 }];
    expect(ptpProgress(input)[0]).toContain('local Delay_Req TX timestamp validation failed');
  });
});
