import { describe, expect, it } from 'vitest';
import { buildHardwareCockpit, buildSimulationCockpit, formatPTPTimestamp } from '../../src/features/timestick/cockpit-data';
import type { V3MeasuredSample, V3RunStatus } from '../../src/features/timestick/native';
import type { TimingSample } from '../../src/features/timestick/simulation';

// A completed exchange from the archived native follower run on 2026-10-22.
const point = (changes: Partial<V3MeasuredSample> = {}): V3MeasuredSample => ({
  cookie: 1, delaySequence: 38002, generation: 3, hostMonotonicNanoseconds: '684437711019541',
  meanPathDelayNanoseconds: 302537, offsetNanoseconds: -7013175, syncSequence: 54479,
  t1: '684437.673622958', t2: '684437.666912320', t3: '684437.685109954', t4: '684437.692425666', ...changes,
});
const status = (samples: V3MeasuredSample[], changes: Partial<V3RunStatus> = {}): V3RunStatus => ({
  connected: true, running: true, kind: 'follower', state: 'running', stage: 'Hardware exchange measured',
  samples, frequencyRestoration: 'unverified', restorationExplanation: '', measuredControlRunCompleted: false,
  ptpSynchronized: false, reportAvailable: false, runId: 'example-run', ...changes,
});
const simulation = (changes: Partial<TimingSample> = {}): TimingSample => ({
  trueOffsetNs: 120, seconds: 4, offsetNs: 120, pathDelayNs: 400, correctionPpb: -3,
  state: 'locked', accepted: true, ppsActive: false, reference: true, ...changes,
});
const ns = (text: string): bigint => {
  const [seconds, nanoseconds] = text.split('.');
  return BigInt(seconds) * 1_000_000_000n + BigInt(nanoseconds);
};

describe('PTP cockpit data provenance', () => {
  it('preserves all four real timestamps and nonzero message IDs without changing their meaning', () => {
    const result = buildHardwareCockpit(status([point()]));
    expect(result.exchange).toMatchObject({ ...point(), acknowledgedCorrectionPPB: null,
      provenance: 'native_completed_exchange', relativeSeconds: 0 });
    expect(result).toMatchObject({ source: 'hardware', followUp: 'not_exposed', synchronized: false,
      sampleCount: 1, rejectedSamples: 0, runId: 'example-run' });
    expect(result.note).toContain('Observed message metadata is presented separately');
    expect(result.note).toContain('Delay_Resp carries T4');
    expect(result.timestampProvenance.reference).toContain('not independently verified');
    expect(result.exchange).not.toHaveProperty('followUpReceivedAt');
    expect(result.exchange).not.toHaveProperty('delayResponseTransmittedAt');
  });

  it('formats the full 48-bit PTP range exactly and rejects malformed or truncated timestamps', () => {
    expect(formatPTPTimestamp('281474976710655.999999999')).toBe('281474976710655.999999999');
    expect(formatPTPTimestamp('0.000000000')).toBe('0.000000000');
    for (const text of ['281474976710656.000000000', '-1.000000000', '01.000000001',
      '1.1', '1.0000000000', '1e6.000000000', ' 1.000000000', '', undefined, null]) {
      expect(formatPTPTimestamp(text)).toBe('Not recorded');
    }
  });

  it('subtracts host ticks before conversion, retaining single-nanosecond intervals above 2^53', () => {
    const result = buildHardwareCockpit(status([
      point({ hostMonotonicNanoseconds: '9007199254740993000' }),
      point({ hostMonotonicNanoseconds: '9007199254740993001', cookie: 2 }),
    ]));
    expect(result.exchange?.hostMonotonicNanoseconds).toBe('9007199254740993001');
    expect(result.exchange?.relativeSeconds).toBe(1e-9);
    expect(result.sampleCount).toBe(2);
  });

  it('does not synthesize a quartet from a clock read, connection or packet diagnostic', () => {
    expect(buildHardwareCockpit(null).exchange).toBeNull();
    expect(buildHardwareCockpit(status([], { clock: { seconds: '1000', nanoseconds: 0,
      appliedPPB: 0, generation: 3, rawAddend: 0 } })).exchange).toBeNull();
    expect(buildHardwareCockpit(status([point()], { kind: 'packet_diagnostic' })).exchange).toBeNull();
  });

  it('rejects incomplete quartets and bad IDs without promoting neighboring samples', () => {
    const rows = [point({ t3: '' }), point({ t4: '1.1000000000' }), point({ generation: 0 }),
      point({ cookie: 0 }), point({ syncSequence: -1 }), point({ delaySequence: 65536 }),
      point({ offsetNanoseconds: NaN }), point({ meanPathDelayNanoseconds: -1 }),
      point({ hostMonotonicNanoseconds: '18446744073709551616' }), point()];
    const result = buildHardwareCockpit(status(rows));
    expect(result.sampleCount).toBe(1);
    expect(result.rejectedSamples).toBe(9);
    expect(result.exchange?.t1).toBe(point().t1);
  });

  it('rejects duplicate cookies, backward ticks and excessively large relative intervals', () => {
    const result = buildHardwareCockpit(status([
      point({ hostMonotonicNanoseconds: '100' }),
      point({ hostMonotonicNanoseconds: '101', syncSequence: 2 }),
      point({ hostMonotonicNanoseconds: '99', cookie: 2 }),
      point({ hostMonotonicNanoseconds: '9007199254741092', cookie: 3 }),
      point({ hostMonotonicNanoseconds: '102', cookie: 2 }),
    ]));
    expect(result.sampleCount).toBe(2);
    expect(result.rejectedSamples).toBe(3);
    expect(result.exchange?.relativeSeconds).toBe(2e-9);
  });

  it('retains generation-qualified IDs across generation changes and does not join epochs', () => {
    const result = buildHardwareCockpit(status([point(), point({ generation: 4,
      hostMonotonicNanoseconds: '684437711019542', t1: '10.000000001', t2: '10.000000002',
      t3: '10.000000003', t4: '10.000000004' })]));
    expect(result.sampleCount).toBe(2);
    expect(result.exchange).toMatchObject({ generation: 4, t1: '10.000000001', t4: '10.000000004' });
  });

  it('shows only actual integer acknowledgement values and preserves native corrected estimates', () => {
    for (const value of [undefined, NaN, 1.5, 2147483648]) {
      expect(buildHardwareCockpit(status([point({ acknowledgedCorrectionPPB: value })]))
        .exchange?.acknowledgedCorrectionPPB).toBeNull();
    }
    for (const value of [0, -1000, 1000]) {
      expect(buildHardwareCockpit(status([point({ acknowledgedCorrectionPPB: value })]))
        .exchange?.acknowledgedCorrectionPPB).toBe(value);
    }
    // Correction fields are not available here, so do not recompute from raw T1..T4.
    expect(buildHardwareCockpit(status([point({ offsetNanoseconds: 0.125 })])).exchange?.offsetNanoseconds).toBe(0.125);
  });

  it('does not infer synchronization or liveness from a completed or failed historical run', () => {
    for (const state of ['completed', 'failed', 'cancelled'] as const) {
      const result = buildHardwareCockpit(status([point()], { state, running: false, connected: false }));
      expect(result.running).toBe(false);
      expect(result.synchronized).toBe(false);
      expect(result.exchange).not.toBeNull();
    }
  });

  it('constructs educational quartets with exact rounded offset/delay and no invented protocol IDs', () => {
    for (const offset of [-7000000.4, 0, 123.7]) {
      const result = buildSimulationCockpit(simulation({ offsetNs: offset, pathDelayNs: 400.4 }), true);
      const x = result.exchange!;
      expect(result).toMatchObject({ source: 'simulation', followUp: 'illustrative', synchronized: false });
      expect(x).toMatchObject({ provenance: 'educational_construction', generation: null, syncSequence: null,
        delaySequence: null, cookie: null, hostMonotonicNanoseconds: null, acknowledgedCorrectionPPB: null });
      const forward = ns(x.t2) - ns(x.t1), reverse = ns(x.t4) - ns(x.t3);
      expect((forward - reverse) / 2n).toBe(BigInt(Math.round(offset)));
      expect((forward + reverse) / 2n).toBe(400n);
      expect(ns(x.t3) - ns(x.t2)).toBe(1000000n);
      expect(result.note).toContain('arbitrary epoch');
    }
  });

  it('does not draw educational timestamps for missing, rejected, holdover or invalid data', () => {
    const cases = [undefined, simulation({ accepted: false }), simulation({ reference: false }),
      simulation({ offsetNs: null }), simulation({ pathDelayNs: null }), simulation({ pathDelayNs: -1 }),
      simulation({ seconds: NaN }), simulation({ seconds: -1 }), simulation({ seconds: Number.MAX_VALUE }),
      simulation({ offsetNs: Number.MAX_SAFE_INTEGER + 1 })];
    for (const sample of cases) expect(buildSimulationCockpit(sample, false).exchange).toBeNull();
  });

  it('does not mutate either source or substitute simulation for an incomplete hardware record', () => {
    const input = status([point({ t1: '' })]);
    const before = JSON.stringify(input);
    const hardware = buildHardwareCockpit(input);
    buildSimulationCockpit(simulation(), true);
    expect(JSON.stringify(input)).toBe(before);
    expect(hardware.exchange).toBeNull();
    expect(hardware.source).toBe('hardware');
  });
});
