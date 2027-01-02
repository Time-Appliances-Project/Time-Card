import { describe, expect, it } from 'vitest';
import { appServoConfigKey, appServoNames, defaultAppServo, recordedAppServoRuns, recordedServoName, validateAppServo } from '../../../../packages/timestick-client/app-servo';
import { midiSession } from '../../src/features/timestick/midi-session';
import { savedMIDIDashboard } from '../../src/features/timestick/midi-data';
describe('app servo configuration and recordings', () => {
  it('accepts each algorithm with bounded settings and copies the input', () => {
    for (const kind of Object.keys(appServoNames)) expect(validateAppServo({ ...defaultAppServo, kind }).kind).toBe(kind);
    expect(validateAppServo(defaultAppServo)).not.toBe(defaultAppServo);
  });
  it('keeps the form identity stable across reordered native status dictionaries', () => {
    const entries = Object.entries(defaultAppServo);
    for (let split = 0; split < entries.length; split++) {
      const reordered = validateAppServo(Object.fromEntries([...entries.slice(split), ...entries.slice(0, split)].reverse()));
      expect(appServoConfigKey(reordered)).toBe(appServoConfigKey(defaultAppServo));
    }
    const changed = { kind: 'kalman', kp: 0.35, ki: 0.05, window: 8, maxPpb: 50000,
      maxStepPpb: 5000, outlierNs: 500000, measurementNoiseNs: 125, processNoisePpb: 12, lockThresholdNs: 125, lockSamples: 12 };
    for (const [key, value] of Object.entries(changed)) {
      expect(appServoConfigKey(validateAppServo({ ...defaultAppServo, [key]: value }))).not.toBe(appServoConfigKey(defaultAppServo));
    }
  });
  it('rejects non-finite, fractional, boolean, unsupported and inconsistent settings', () => {
    for (const change of [{ kp: NaN }, { ki: Infinity }, { kp: true }, { kind: 'unknown' }, { window: 3 }, { window: 4.5 },
      { maxPpb: 100001 }, { maxStepPpb: 10001 }, { maxPpb: 100, maxStepPpb: 101 }, { lockThresholdNs: 101, outlierNs: 100 },
      { measurementNoiseNs: 0 }, { processNoisePpb: 0 }, { extra: 1 }]) {
      expect(() => validateAppServo({ ...defaultAppServo, ...change })).toThrow();
    }
  });
  it('binds the saved algorithm to its run generation rather than the current preference', () => {
    const runs = recordedAppServoRuns([{ generation: 1, config: defaultAppServo },
      { generation: 2, config: { ...defaultAppServo, kind: 'kalman' }, recordsLock: true, firstLockSeconds: 15.2 }]);
    expect(recordedServoName(runs, 1)).toBe('App PI');
    expect(recordedServoName(runs, 2)).toBe('App Kalman');
    expect(runs[1]).toMatchObject({ recordsLock: true, firstLockSeconds: 15.2 });
    expect(recordedServoName(runs, 3, true)).toContain('configuration unavailable');
    expect(() => recordedAppServoRuns([...runs, runs[0]])).toThrow();
    expect(() => recordedAppServoRuns([{ generation: 1, config: { ...defaultAppServo, maxPpb: 1e10 } }])).toThrow();
    const saved = savedMIDIDashboard(JSON.stringify({ schemaVersion: 1, source: 'hardware', sessionID: 'test', samples: [], appServoRuns: runs }));
    expect(saved.appServoRuns).toEqual(runs);
  });
  it('admits an explicitly identified app-servo profile only with fresh idle cleanup', () => {
    const status = { connected: true, receiving: true, frames: 1, records: [], commandsSupported: true, commandPortAvailable: true, controlAgeSeconds: 0,
      control: { sequence: 1, operation: 3, result: 0, phase: 9, error: 0, generation: 1, remainingSeconds: 0, nominalAndBuffersRestored: true, armed: false,
        profile: 'AppServo', domain: 42, maximumDurationSeconds: 60 } };
    expect(midiSession(status).ready).toBe(true);
    expect(midiSession({ ...status, control: { ...status.control, nominalAndBuffersRestored: false } }).ready).toBe(false);
  });
});
