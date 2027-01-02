import { describe, expect, it } from 'vitest';
import { defaultConfig } from '../../src/features/timestick/model';
import { endToEndMeasurement, TimingServo } from '../../src/features/timestick/servo';
import { samplesCSV, sampleStats, TimingSimulation } from '../../src/features/timestick/simulation';

describe('Timing controllers', () => {
  it.each(['pi', 'linreg', 'kalman', 'adaptive'] as const)('%s converges against positive and negative oscillator drift', (kind) => {
    for (const sign of [1, -1]) {
      const c = defaultConfig(); c.servo.kind = kind; c.simulation.jitterNs = 0;
      c.simulation.oscillatorPpb *= sign; c.simulation.initialOffsetNs *= sign;
      const sim = new TimingSimulation(c);
      const samples = Array.from({ length: 1000 }, () => sim.step());
      const last = samples.at(-1)!;
      expect(Math.abs(last.offsetNs!)).toBeLessThan(1);
      expect(last.correctionPpb).toBeCloseTo(-c.simulation.oscillatorPpb, 1);
      expect(last.state).toBe('locked');
      expect(samples.every((s) => Number.isFinite(s.correctionPpb) && Math.abs(s.correctionPpb) <= c.servo.maxPpb)).toBe(true);
    }
  });
  it.each(['pi', 'linreg', 'kalman', 'adaptive'] as const)('%s remains bounded under noise and reacquires after reference loss', (kind) => {
    const c = defaultConfig(); c.servo.kind = kind; c.pps.outputEnabled = true;
    const sim = new TimingSimulation(c);
    for (let i = 0; i < 1000; i++) sim.step();
    sim.setReference(false);
    const missing = sim.step(); expect(missing.state).toBe('holdover'); expect(missing.ppsActive).toBe(false); expect(missing.offsetNs).toBeNull();
    for (let i = 0; i < 31; i++) sim.step();
    expect(sim.step().state).toBe('unlocked');
    sim.setReference(true);
    let last = sim.step(); expect(last.state).toBe('acquiring');
    for (let i = 0; i < 1000; i++) last = sim.step();
    expect(last.state).toBe('locked'); expect(Math.abs(last.offsetNs!)).toBeLessThan(c.servo.lockThresholdNs);
  });
  it('rejects non-monotonic, nonfinite and extreme samples without changing correction', () => {
    const c = defaultConfig(); const servo = new TimingServo(c.servo);
    const first = servo.sample(1, 1000);
    for (const [t, phase] of [[1, 0], [2, NaN], [3, Infinity], [4, c.servo.outlierNs + 1]]) {
      const result = servo.sample(t, phase); expect(result.accepted).toBe(false); expect(result.correctionPpb).toBe(first.correctionPpb);
    }
  });
  it('limits integration during saturation and recovers once the phase disturbance clears', () => {
    const c = defaultConfig(); c.servo.maxPpb = 100;
    const servo = new TimingServo(c.servo);
    for (let t = 1; t < 500; t++) expect(servo.sample(t, 1e6).correctionPpb).toBe(-100);
    expect(Math.abs(servo.sample(500, 0).correctionPpb)).toBeLessThan(1);
  });
  it('requires consecutive accepted lock samples and clears them on reference loss', () => {
    const c = defaultConfig(); const servo = new TimingServo(c.servo);
    for (let t = 1; t < c.servo.lockSamples; t++) expect(servo.sample(t, 0).state).toBe('acquiring');
    expect(servo.sample(8, 0).state).toBe('locked');
    expect(servo.sample(9, null).state).toBe('holdover');
    expect(servo.sample(10, 0).state).toBe('acquiring');
  });
  it('runs deterministic scenarios and snapshots configuration at start', () => {
    const c = defaultConfig(); const a = new TimingSimulation(c), b = new TimingSimulation(c);
    c.servo.kp = 0.9;
    expect(a.config.servo.kp).toBe(0.5);
    for (let i = 0; i < 20; i++) expect(a.step()).toEqual(b.step());
    expect(() => a.injectPhase(Infinity)).toThrow();
    expect(() => new TimingSimulation({ ...c, simulation: { ...c.simulation, seed: NaN } })).toThrow();
  });
  it('gates grandmaster reference and PPS honestly, including expired holdover', () => {
    const c = defaultConfig(); c.ptp.role = 'grandmaster'; c.pps.outputEnabled = true; c.pps.allowHoldover = true;
    const sim = new TimingSimulation(c);
    let last = sim.step(); for (let i = 0; i < 500; i++) last = sim.step();
    expect(last.state).toBe('locked'); expect(last.ppsActive).toBe(true);
    sim.setReference(false); expect(sim.step().ppsActive).toBe(true);
    for (let i = 0; i < 31; i++) last = sim.step();
    expect(last.state).toBe('unlocked'); expect(last.ppsActive).toBe(false);
    c.gnss.reference = 'free-running'; expect(new TimingSimulation(c).step().state).toBe('unlocked');
    c.gnss.reference = 'pps'; expect(new TimingSimulation(c).step().reference).toBe(false);
    c.pps.inputEnabled = true; expect(new TimingSimulation(c).step().reference).toBe(true);
    c.gnss.reference = 'gnss'; c.gnss.enabled = false; expect(new TimingSimulation(c).step().reference).toBe(false);
  });
  it('marks exports as simulated and excludes rejected samples from statistics', () => {
    const sim = new TimingSimulation(defaultConfig()); const a = sim.step(); sim.setReference(false); const b = sim.step();
    expect(sampleStats([a, b])?.count).toBe(1);
    expect(sampleStats([])).toBeNull();
    expect(samplesCSV([a, b])).toContain('simulation,2,,');
  });
});

describe('End-to-end timestamp arithmetic', () => {
  it('recovers known delay and offset with correction and asymmetry', () => {
    // 100 ns mean delay, 20 ns local offset, 4/6 ns residence correction.
    expect(endToEndMeasurement(0, 124, 200, 286, 4, 6)).toEqual({ delayNs: 100, offsetNs: 20 });
    expect(endToEndMeasurement(0, 124, 200, 286, 4, 6, 5).offsetNs).toBe(15);
  });
  it('refuses invalid time values or impossible delay', () => {
    expect(() => endToEndMeasurement(0, NaN, 0, 0)).toThrow();
    expect(() => endToEndMeasurement(100, 0, 100, 0)).toThrow('Negative path delay');
  });
});
