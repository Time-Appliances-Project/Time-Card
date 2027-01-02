import { defaultConfig, parseProfile, TimeStickConfig } from './model';
import { sampleStats, TimingSample, TimingSimulation } from './simulation';

export const CONTEST_SCENARIO = 'servo-lab-v1';
export const contestRules = {
  id: CONTEST_SCENARIO, title: 'Servo Sprint', track: 'simulation', durationSeconds: 1000,
  description: 'A fixed 1 Hz reference, +20 µs initial phase, +250 ppb oscillator error and 100 ns RMS uniform noise. Reference disappears for 30 seconds at t=601, then returns with a +10 µs phase disturbance at t=631.',
  ranking: 'Eligible entries rank by steady-state offset RMS, then acquisition time. Exact ties share a rank. Eligibility requires acquisition, recovery and at least 95% locked samples in t=201..600. One latest entry per attendee.',
};

export interface ContestMetrics {
  rmsNs: number; p95Ns: number; peakNs: number; biasNs: number; stddevNs: number;
  acquisitionSeconds: number | null; recoverySeconds: number | null;
  lockedPercent: number; holdoverEndErrorNs: number; maxCorrectionPpb: number; eligible: boolean;
}
export interface ContestResult { scenarioId: string; servo: TimeStickConfig['servo']; metrics: ContestMetrics }

export function runContest(servo: unknown): ContestResult {
  const config = defaultConfig();
  const parsed = parseProfile(JSON.stringify({ ...config, servo }));
  // Only algorithm tuning is contestant-controlled. Limits, scoring and the test stimulus are fixed.
  config.servo = { ...parsed.servo, maxPpb: 100_000, lockThresholdNs: 500, lockSamples: 8,
    outlierNs: 100_000_000, holdoverSeconds: 30 };
  const sim = new TimingSimulation(config);
  const samples: TimingSample[] = [];
  for (let t = 1; t <= 1000; t++) {
    if (t === 601) sim.setReference(false);
    if (t === 631) { sim.setReference(true); sim.injectPhase(10_000); }
    samples.push(sim.step());
  }
  const stable = samples.slice(200, 600);
  const stats = sampleStats(stable)!;
  const values = stable.map((s) => Math.abs(s.offsetNs!)).sort((a, b) => a - b);
  const acquisition = samples.slice(0, 600).find((s) => s.state === 'locked');
  const recovery = samples.slice(630).find((s) => s.state === 'locked');
  const lockedPercent = stable.filter((s) => s.state === 'locked').length / stable.length * 100;
  return { scenarioId: CONTEST_SCENARIO, servo: config.servo, metrics: {
    rmsNs: stats.rmsNs, p95Ns: values[Math.ceil(values.length * 0.95) - 1], peakNs: stats.peakNs,
    biasNs: stats.meanNs, stddevNs: stats.stddevNs, acquisitionSeconds: acquisition?.seconds ?? null,
    recoverySeconds: recovery ? recovery.seconds - 630 : null, lockedPercent,
    holdoverEndErrorNs: Math.abs(samples[629].trueOffsetNs),
    maxCorrectionPpb: Math.max(...samples.map((s) => Math.abs(s.correctionPpb))),
    eligible: !!acquisition && !!recovery && lockedPercent >= 95,
  } };
}

export type OrderStatus = 'requested' | 'accepted' | 'preparing' | 'shipped' | 'fulfilled' | 'declined' | 'cancelled';
export const orderTransitions: Record<OrderStatus, OrderStatus[]> = {
  requested: ['accepted', 'declined', 'cancelled'], accepted: ['preparing', 'declined', 'cancelled'],
  preparing: ['shipped', 'fulfilled', 'cancelled'], shipped: ['fulfilled'], fulfilled: [], declined: [], cancelled: [],
};
export interface TimeStickRequest {
  name: string; email: string; affiliation: string; phone: string; country: string;
  delivery: 'conference-pickup' | 'shipping'; address: string; model: 'timestick-v3';
  quantity: 1 | 2; notes: string; consent: true; clientRequestId: string;
}
export interface TimeStickOrder extends Omit<TimeStickRequest, 'model' | 'quantity'> {
  // Previously submitted requests retain their original product and quantity.
  model: 'timestick-1' | 'timestick-2' | 'timestick-v3' | 'recommend'; quantity: number;
  id: string; status: OrderStatus; revision: number; tracking: string; fulfillmentNote: string;
  createdAt: string; updatedAt: string; personalDataRemoved?: boolean;
}
export interface LeaderboardEntry extends ContestResult {
  id: string; alias: string; submittedAt: string; isMine: boolean; rank: number | null;
}
export interface ContestBoard {
  rules: typeof contestRules; isOpen: boolean; revision: number; entries: LeaderboardEntry[]; nextPage: number | null;
  totalEntries: number; qualifiedEntries: number; myEntry: LeaderboardEntry | null; leader: LeaderboardEntry | null; fetchedAt: string;
}
