import { ServoState } from './servo';

/** Relative elapsed time only. No absolute PHC timestamp is converted to Number. */
export interface TelemetrySample {
  seconds: number;
  generation?: number;
  runElapsedSeconds?: number;
  offsetNs: number | null;
  pathDelayNs: number | null;
  correctionPpb: number | null;
  accepted: boolean;
  state: ServoState;
}
export type TelemetryMetric = 'offsetNs' | 'pathDelayNs' | 'correctionPpb';
export type TelemetrySource = 'simulation' | 'hardware';

export function metricValue(sample: TelemetrySample, metric: TelemetryMetric) {
  const value = sample[metric];
  // A retained frequency command remains meaningful during holdover.
  return (metric === 'correctionPpb' || sample.accepted) &&
    value !== null && Number.isFinite(value) ? value : null;
}

export function telemetryWindow(samples: readonly TelemetrySample[], seconds: number | null) {
  const finite = samples.slice(-600).filter((s) => Number.isFinite(s.seconds));
  const end = finite.at(-1)?.seconds;
  if (end === undefined) return [];
  return seconds === null ? finite : finite.filter((s) => s.seconds >= end - seconds);
}

export function telemetryStatisticsWindow(
  visible: readonly TelemetrySample[],
  run: readonly TelemetrySample[],
  mode: 'auto' | 'warmup' | 'full',
  warmupSeconds: number,
  lock?: { firstSeconds?: number },
) {
  if (mode === 'full') return { samples: visible, basis: 'full' as const };
  const generation = run.at(-1)?.generation;
  const first = run.find((sample) => sample.generation === generation);
  const locked = mode === 'auto'
    ? lock?.firstSeconds ?? run.find((sample) => sample.generation === generation
      && sample.state === 'locked' && metricValue(sample, 'offsetNs') !== null)?.seconds
    : undefined;
  if (mode === 'auto' && lock && locked === undefined) return { samples: [], basis: 'waiting' as const };
  const start = locked ?? (first ? (first.runElapsedSeconds === undefined
    ? (first === run[0] ? 0 : first.seconds) : first.seconds - first.runElapsedSeconds) + warmupSeconds : Infinity);
  return {
    samples: visible.filter((sample) => sample.generation === generation && sample.seconds >= start),
    basis: locked === undefined ? 'warmup' as const : 'lock' as const,
  };
}

export function telemetrySummary(samples: readonly TelemetrySample[]) {
  const offsets = samples.flatMap((s) => {
    const value = metricValue(s, 'offsetNs');
    return value === null ? [] : [value];
  });
  if (!offsets.length) return null;
  const mean = offsets.reduce((a, b) => a + b, 0) / offsets.length;
  const absolute = offsets.map(Math.abs).sort((a, b) => a - b);
  return {
    accepted: offsets.length, missingOrRejected: samples.length - offsets.length,
    rmsNs: Math.sqrt(offsets.reduce((sum, value) => sum + value ** 2, 0) / offsets.length),
    stddevNs: Math.sqrt(offsets.reduce((sum, value) => sum + (value - mean) ** 2, 0) / offsets.length),
    meanNs: mean, peakNs: absolute.at(-1)!,
    p95Ns: absolute[Math.max(0, Math.ceil(absolute.length * .95) - 1)],
    // Sample coverage, not elapsed-time coverage or an accuracy claim.
    lockedPercent: samples.length ? 100 * samples.filter((s) =>
      s.state === 'locked' && metricValue(s, 'offsetNs') !== null).length / samples.length : 0,
  };
}

export function plotGeometry(samples: readonly TelemetrySample[], metric: TelemetryMetric, minimumCenteredOffsetNs?: number) {
  const values = samples.map((sample) => metricValue(sample, metric));
  const valid = values.filter((value): value is number => value !== null);
  const anchor = metric === 'offsetNs' || !valid.length ? [0] : [];
  const low = Math.min(...anchor, ...valid), high = Math.max(...anchor, ...valid);
  const padding = Math.max(1, high - low) * .12;
  const peak = Math.max(-low, high);
  const radius = metric === 'offsetNs' && minimumCenteredOffsetNs
    ? (peak <= minimumCenteredOffsetNs ? minimumCenteredOffsetNs : peak * 1.12)
    : undefined;
  const min = radius === undefined ? low - padding : -radius;
  const max = radius ?? high + padding;
  const start = samples[0]?.seconds ?? 0;
  const end = samples.at(-1)?.seconds ?? start;
  const span = Math.max(end - start, .001);
  const intervals = samples.slice(1).map((s, i) => s.seconds - samples[i].seconds)
    .filter((dt) => dt > 0).sort((a, b) => a - b);
  const typicalInterval = intervals[Math.floor(intervals.length / 2)] ?? Infinity;
  const x = (seconds: number) => 58 + (seconds - start) / span * 288;
  const y = (value: number) => 18 + (max - value) / (max - min) * 154;
  const segments: { x: number; y: number; index: number }[][] = [[]];
  samples.forEach((sample, index) => {
    const segment = segments[segments.length - 1];
    const dt = index ? sample.seconds - samples[index - 1].seconds : 0;
    if (index && (dt <= 0 || dt > typicalInterval * 3) && segment.length) segments.push([]);
    const value = values[index];
    if (value === null) {
      if (segments[segments.length - 1].length) segments.push([]);
    } else segments[segments.length - 1].push({ x: x(sample.seconds), y: y(value), index });
  });
  return { min, max, start, end, x, y, values, segments: segments.filter((s) => s.length) };
}

export function offsetDistribution(samples: readonly TelemetrySample[], binCount = 16) {
  if (!Number.isInteger(binCount) || binCount < 2 || binCount > 64) throw new Error('Invalid histogram bins.');
  const values = samples.flatMap((sample) => {
    const value = metricValue(sample, 'offsetNs');
    return value === null ? [] : [value];
  });
  const limit = Math.max(1, ...values.map(Math.abs));
  const counts = Array.from({ length: binCount }, () => 0);
  for (const value of values) {
    const index = Math.min(binCount - 1, Math.floor((value + limit) / (2 * limit) * binCount));
    counts[index]++;
  }
  return { counts, limit, count: values.length, maximum: Math.max(1, ...counts) };
}
