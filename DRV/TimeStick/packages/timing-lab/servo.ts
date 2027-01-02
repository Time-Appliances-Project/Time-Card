import { TimeStickConfig } from './model';

export type ServoState = 'acquiring' | 'locked' | 'holdover' | 'unlocked';
export interface ServoResult { correctionPpb: number; state: ServoState; accepted: boolean; reason?: string }
export const clamp = (v: number, limit: number) => Math.max(-limit, Math.min(limit, v));

/** Offset is local minus reference, in ns. Positive correction speeds up the local clock.
 * These are experimental controllers for the laboratory simulator, not linuxptp algorithms.
 */
export class TimingServo {
  private time: number | null = null;
  private acceptedTime: number | null = null;
  private integral = 0;
  private correction = 0;
  private good = 0;
  private noise = 0;
  private phase = 0;
  private drift = 0;
  private p00 = 1e12;
  private p01 = 0;
  private p11 = 1e8;
  private integratedCorrection = 0;
  private history: { t: number; y: number }[] = [];
  private initialized = false;

  constructor(private readonly config: TimeStickConfig['servo']) {}

  sample(timeSeconds: number, offsetNs: number | null): ServoResult {
    if (!Number.isFinite(timeSeconds) || (this.time !== null && timeSeconds <= this.time)) {
      return { correctionPpb: this.correction, state: 'unlocked', accepted: false, reason: 'Non-monotonic sample time' };
    }
    const dt = this.time === null ? 1 : timeSeconds - this.time;
    this.time = timeSeconds;
    this.integratedCorrection += this.correction * dt;
    if (offsetNs === null || !Number.isFinite(offsetNs) || Math.abs(offsetNs) > this.config.outlierNs) {
      this.good = 0;
      const age = this.acceptedTime === null ? Infinity : timeSeconds - this.acceptedTime;
      return { correctionPpb: this.correction, state: age <= this.config.holdoverSeconds ? 'holdover' : 'unlocked', accepted: false,
        reason: offsetNs === null ? 'Reference missing' : 'Sample rejected' };
    }
    // Long gaps invalidate estimator history. Retain the last correction as the starting point.
    if (this.acceptedTime !== null && timeSeconds - this.acceptedTime > Math.max(4 * dt, this.config.holdoverSeconds)) this.resetEstimator();
    const measurementDt = this.acceptedTime === null ? dt : timeSeconds - this.acceptedTime;
    this.acceptedTime = timeSeconds;
    const s = this.config;
    let correction: number;
    switch (s.kind) {
      case 'linreg': {
        // Remove our applied correction from phase before estimating free oscillator drift.
        this.history.push({ t: timeSeconds, y: offsetNs - this.integratedCorrection });
        if (this.history.length > s.window) this.history.shift();
        const n = this.history.length;
        const mt = this.history.reduce((a, v) => a + v.t, 0) / n;
        const my = this.history.reduce((a, v) => a + v.y, 0) / n;
        const denominator = this.history.reduce((a, v) => a + (v.t - mt) ** 2, 0);
        const slope = denominator > 0 ? this.history.reduce((a, v) => a + (v.t - mt) * (v.y - my), 0) / denominator : -this.correction;
        correction = -slope - Math.min(s.kp, 0.8 / dt) * offsetNs;
        break;
      }
      case 'kalman': {
        if (!this.initialized) { this.phase = offsetNs; this.drift = -this.correction; this.initialized = true; }
        const d = measurementDt;
        this.phase += (this.drift + this.correction) * d;
        const q = s.processNoisePpb ** 2;
        const a = this.p00 + 2 * d * this.p01 + d * d * this.p11 + q * d ** 3 / 3;
        const b = this.p01 + d * this.p11 + q * d * d / 2;
        const c = this.p11 + q * d;
        const r = s.measurementNoiseNs ** 2;
        const k0 = a / (a + r), k1 = b / (a + r), innovation = offsetNs - this.phase;
        this.phase += k0 * innovation; this.drift += k1 * innovation;
        this.p00 = Math.max(0, (1 - k0) * a); this.p01 = (1 - k0) * b;
        this.p11 = Math.max(0, c - k1 * b);
        correction = -this.drift - Math.min(s.kp, 0.8 / dt) * this.phase;
        break;
      }
      default: {
        this.noise = 0.9 * this.noise + 0.1 * Math.abs(offsetNs - this.phase);
        this.phase = offsetNs;
        const gain = s.kind === 'adaptive' ? Math.max(0.1, 1 / (1 + this.noise / Math.max(s.measurementNoiseNs, 1))) : 1;
        const kp = Math.min(s.kp * gain, 0.8 / dt);
        const ki = Math.min(s.ki * gain, 0.2 / (dt * dt));
        const candidate = this.integral - ki * offsetNs * dt;
        const raw = candidate - kp * offsetNs;
        // Conditional integration: do not accumulate further into actuator saturation.
        if (Math.abs(raw) <= s.maxPpb || Math.sign(-offsetNs) !== Math.sign(raw)) this.integral = clamp(candidate, s.maxPpb);
        correction = this.integral - kp * offsetNs;
      }
    }
    this.correction = clamp(correction, s.maxPpb);
    this.good = Math.abs(offsetNs) <= s.lockThresholdNs ? this.good + 1 : 0;
    return { correctionPpb: this.correction, state: this.good >= s.lockSamples ? 'locked' : 'acquiring', accepted: true };
  }

  private resetEstimator() {
    this.history = []; this.initialized = false; this.integral = this.correction;
    this.p00 = 1e12; this.p01 = 0; this.p11 = 1e8; this.good = 0;
  }
}

/** Relative timestamps in ns, after subtraction of the same nearby epoch.
 * Do not convert absolute hardware seconds + nanoseconds into a JS number.
 * Correction terms are already converted from scaled wire units to nanoseconds.
 */
export function endToEndMeasurement(t1: number, t2: number, t3: number, t4: number,
  forwardCorrectionNs = 0, reverseCorrectionNs = 0, asymmetryNs = 0) {
  if (![t1, t2, t3, t4, forwardCorrectionNs, reverseCorrectionNs, asymmetryNs].every(Number.isFinite)) throw new Error('Invalid timestamp.');
  const forward = t2 - t1 - forwardCorrectionNs;
  const reverse = t4 - t3 - reverseCorrectionNs;
  const delayNs = (forward + reverse) / 2;
  if (delayNs < 0) throw new Error('Negative path delay. Check timestamp correlation.');
  return { offsetNs: (forward - reverse) / 2 - asymmetryNs, delayNs };
}
