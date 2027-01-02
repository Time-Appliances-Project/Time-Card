import { validateAppServo, type AppServoConfig, type ServoAlgorithm } from './app-servo';
import type { MIDITimingRecord } from './types';
import { correctionAddend } from './wire';

/** Device T3 supplies elapsed time. A proposal commits only after matching hardware readback. */
export class AppServoEngine {
  readonly config: AppServoConfig;
  appliedPpb = 0; effectivePpb = 0; goodSamples = 0;
  private previousTime?: number; private requested?: number;
  private applyDelay = 0; private previousEffective = 0;
  private integral = 0; private integratedCorrection = 0; private phase = 0; private drift = 0; private noise = 0;
  private p00 = 1e12; private p01 = 0; private p11 = 1e8;
  private history: [number, number][] = [];
  constructor(config: AppServoConfig, private readonly custom?: ServoAlgorithm) {
    this.config = validateAppServo(config);
  }
  fork() { const result = new AppServoEngine(this.config, this.custom); Object.assign(result, this); result.history = this.history.map(([t, y]) => [t, y]); return result; }
  propose(time: number, offset: number, initialInterval: number, maximumInterval = 2, exchange?: MIDITimingRecord): number {
    const c = this.config;
    if (this.requested !== undefined || !Number.isFinite(time) || !Number.isFinite(offset) || Math.abs(offset) > c.outlierNs || !Number.isFinite(initialInterval) || initialInterval < 0.25 || initialInterval > Math.min(1, maximumInterval)) throw new Error('Invalid or rejected servo measurement. Stop and check the reference.');
    const first = this.previousTime === undefined, dt = first ? initialInterval : time - this.previousTime!;
    if (!(dt > 0 && dt <= maximumInterval)) throw new Error('Servo measurement time is stale or non-monotonic.');
    const controlledPhase = first ? 0 : this.previousEffective * Math.min(dt, this.applyDelay) + this.effectivePpb * Math.max(0, dt - this.applyDelay);
    this.integratedCorrection += controlledPhase;
    const proportional = Math.min(c.kp, 0.8 / dt);
    const lower = Math.max(-c.maxPpb, this.appliedPpb - c.maxStepPpb), upper = Math.min(c.maxPpb, this.appliedPpb + c.maxStepPpb);
    let target: number;
    if (this.custom) {
      if (!exchange) throw new Error('The custom servo requires a hardware exchange.');
      target = this.custom.propose({
        elapsedSeconds: time, intervalSeconds: dt, offsetNanoseconds: offset,
        appliedPpb: this.appliedPpb, effectivePpb: this.effectivePpb,
        applicationDelayNs: this.applyDelay * 1e9, exchange: structuredClone(exchange),
      });
    } else if (c.kind === 'linreg') {
      this.history.push([time, offset - this.integratedCorrection]); if (this.history.length > c.window) this.history.shift();
      const { slope } = this.regression();
      target = -slope - proportional * offset;
    } else if (c.kind === 'kalman') {
      if (first) { this.phase = offset; this.drift = -this.effectivePpb; } else this.phase += this.drift * dt + controlledPhase;
      const d = first ? 0 : dt, q = c.processNoisePpb ** 2, r = c.measurementNoiseNs ** 2;
      const a = this.p00 + 2 * d * this.p01 + d * d * this.p11 + q * d ** 3 / 3;
      const b = this.p01 + d * this.p11 + q * d * d / 2, covariance = this.p11 + q * d;
      const k0 = a / (a + r), k1 = b / (a + r), innovation = offset - this.phase;
      this.phase += k0 * innovation; this.drift += k1 * innovation;
      this.p00 = (1 - k0) ** 2 * a + k0 * k0 * r;
      this.p01 = (1 - k0) * (b - k1 * a) + k0 * k1 * r;
      this.p11 = Math.max(0, covariance - 2 * k1 * b + k1 * k1 * (a + r));
      target = -this.drift - proportional * this.phase;
    } else {
      if (c.kind === 'adaptive') {
        this.history.push([time, offset - this.integratedCorrection]); if (this.history.length > 16) this.history.shift();
        if (this.history.length >= 4) {
          const { mt, my, slope } = this.regression();
          const variance = this.history.reduce((sum, [t, y]) => sum + (y - my - slope * (t - mt)) ** 2, 0) / (this.history.length - 2);
          this.noise = 0.9 * this.noise + 0.1 * Math.sqrt(Math.max(0, variance));
        }
      }
      this.phase = offset;
      const gain = c.kind === 'adaptive' ? Math.max(0.1, 1 / (1 + this.noise / c.measurementNoiseNs)) : 1;
      const kp = Math.min(c.kp * gain, 0.8 / dt), ki = Math.min(c.ki * gain, 0.2 / (dt * dt));
      const candidate = this.integral - ki * offset * dt, raw = candidate - kp * offset;
      if (raw >= lower && raw <= upper || raw > upper && offset > 0 || raw < lower && offset < 0) this.integral = Math.max(-c.maxPpb, Math.min(c.maxPpb, candidate));
      target = this.integral - kp * offset;
    }
    if (![target, this.p00, this.p01, this.p11].every(Number.isFinite)) throw new Error('Servo estimator became non-finite.');
    const clamped = Math.max(lower, Math.min(upper, target)), result = Math.sign(clamped) * Math.round(Math.abs(clamped));
    this.goodSamples = Math.abs(offset) <= c.lockThresholdNs ? Math.min(c.lockSamples, this.goodSamples + 1) : 0;
    this.previousTime = time; this.requested = result; return result;
  }
  private regression() {
    const n = this.history.length, mt = this.history.reduce((s, v) => s + v[0], 0) / n, my = this.history.reduce((s, v) => s + v[1], 0) / n;
    const denominator = this.history.reduce((s, [t]) => s + (t - mt) ** 2, 0);
    const slope = denominator > 0 ? this.history.reduce((s, [t, y]) => s + (t - mt) * (y - my), 0) / denominator : -this.effectivePpb;
    return { mt, my, slope };
  }
  acknowledge(ppb: number, addend: number, applicationDelayNs: number) {
    if (addend !== correctionAddend(ppb)) throw new Error('Servo correction readback did not match the request.');
    const effectivePpb = (addend - 0x80000000) * 1e9 / 0x80000000;
    this.acknowledgeFrequency(ppb, effectivePpb, applicationDelayNs);
    this.custom?.acknowledge?.({ requestedPpb: ppb, acknowledgedPpb: ppb, effectivePpb, addend, applicationDelayNs });
  }
  acknowledgeFrequency(ppb: number, effectivePpb: number, applicationDelayNs: number) {
    if (this.requested === undefined || this.requested !== ppb || !Number.isFinite(effectivePpb) || Math.abs(effectivePpb - ppb) > 1 || !Number.isInteger(applicationDelayNs) || applicationDelayNs < 0 || applicationDelayNs > 2000000000) throw new Error('Servo correction readback did not match the request.');
    this.previousEffective = this.effectivePpb; this.effectivePpb = effectivePpb;
    this.appliedPpb = ppb; this.applyDelay = applicationDelayNs / 1e9; this.requested = undefined;
  }
}
