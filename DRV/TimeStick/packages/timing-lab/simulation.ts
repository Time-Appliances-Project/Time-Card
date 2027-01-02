import { TimeStickConfig, validateConfig } from './model';
import { ServoState, TimingServo } from './servo';

export interface TimingSample {
  trueOffsetNs: number;
  seconds: number; offsetNs: number | null; pathDelayNs: number | null; correctionPpb: number;
  state: ServoState; accepted: boolean; ppsActive: boolean; reference: boolean;
}

/** Deterministic oscillator/reference model. No socket or physical clock writes occur here. */
export class TimingSimulation {
  private servo: TimingServo;
  private phase: number;
  private correction = 0;
  private seconds = 0;
  private seed: number;
  private referencePresent = true;
  readonly config: TimeStickConfig;

  constructor(config: TimeStickConfig) {
    const errors = validateConfig(config);
    if (errors.length) throw new Error(errors.join('\n'));
    this.config = JSON.parse(JSON.stringify(config)) as TimeStickConfig;
    this.servo = new TimingServo(this.config.servo);
    this.phase = config.simulation.initialOffsetNs; this.seed = config.simulation.seed;
  }

  setReference(present: boolean) { this.referencePresent = present; }
  injectPhase(ns: number) { if (!Number.isFinite(ns) || Math.abs(ns) > 1e9) throw new Error('Invalid phase disturbance.'); this.phase += ns; }

  step(): TimingSample {
    const c = this.config, dt = 2 ** c.ptp.logSyncInterval;
    this.seconds += dt;
    this.phase += (c.simulation.oscillatorPpb + this.correction) * dt;
    const localReference = c.gnss.reference === 'gnss' ? c.gnss.enabled : c.gnss.reference === 'pps' ? c.pps.inputEnabled : false;
    // Auto uses an available simulated remote GM. Full BMCA is not modeled.
    const reference = this.referencePresent && (c.ptp.role !== 'grandmaster' || localReference);
    const offsetNs = reference ? this.phase + this.noise() * c.simulation.jitterNs : null;
    const result = this.servo.sample(this.seconds, offsetNs);
    this.correction = result.correctionPpb;
    return { trueOffsetNs: this.phase, seconds: this.seconds, offsetNs, pathDelayNs: reference && c.ptp.role !== 'grandmaster' ?
      Math.max(0, c.simulation.pathDelayNs + this.noise() * c.simulation.jitterNs) : null,
      correctionPpb: result.correctionPpb, state: result.state, accepted: result.accepted, reference,
      ppsActive: c.pps.outputEnabled && (result.state === 'locked' || (c.pps.allowHoldover && result.state === 'holdover')) };
  }

  private noise() {
    this.seed = (Math.imul(1664525, this.seed) + 1013904223) >>> 0;
    return (this.seed / 0x100000000 * 2 - 1) * Math.sqrt(3);
  }
}

export function sampleStats(samples: TimingSample[]) {
  const values = samples.filter((s) => s.accepted && s.offsetNs !== null).map((s) => s.offsetNs!);
  if (!values.length) return null;
  const mean = values.reduce((a, b) => a + b, 0) / values.length;
  return { count: values.length, meanNs: mean, rmsNs: Math.sqrt(values.reduce((a, b) => a + b * b, 0) / values.length),
    peakNs: Math.max(...values.map(Math.abs)), stddevNs: Math.sqrt(values.reduce((a, b) => a + (b - mean) ** 2, 0) / values.length) };
}

export function samplesCSV(samples: TimingSample[]) {
  return 'source,elapsed_s,offset_ns,path_delay_ns,correction_ppb,state,accepted,pps_active,reference\n' + samples.map((s) =>
    ['simulation', s.seconds, s.offsetNs ?? '', s.pathDelayNs ?? '', s.correctionPpb, s.state, s.accepted, s.ppsActive, s.reference].join(',')).join('\n');
}
