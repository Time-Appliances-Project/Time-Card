import { describe, expect, it } from 'vitest';
import { metricValue, offsetDistribution, plotGeometry, telemetryStatisticsWindow, telemetrySummary, telemetryWindow,
  TelemetrySample } from '../../../../packages/timing-lab/telemetry';

const sample = (seconds: number, offsetNs: number | null = 0, accepted = true): TelemetrySample =>
  ({ seconds, offsetNs, accepted, pathDelayNs: 200, correctionPpb: -25, state: accepted ? 'locked' : 'holdover' });

describe('Timing telemetry', () => {
  it('uses elapsed time for windows and limits retained data', () => {
    const input = Array.from({ length: 800 }, (_, i) => sample(i * .5));
    expect(telemetryWindow(input, null)).toHaveLength(600);
    expect(telemetryWindow(input, 30)).toHaveLength(61);
    expect(telemetryWindow(input, 30)[0].seconds).toBe(369.5);
    expect(telemetryWindow([], 120)).toEqual([]);
  });
  it('keeps actual timestamps on the horizontal axis and does not bridge losses', () => {
    const input = [sample(0, 10), sample(1, 20), sample(2, null, false), sample(3, 30),
      sample(4, 40), sample(100, 50)];
    const graph = plotGeometry(input, 'offsetNs');
    expect(graph.segments.map((s) => s.map((p) => p.index))).toEqual([[0, 1], [3, 4], [5]]);
    expect(graph.x(1) - graph.x(0)).toBeCloseTo(2.88);
    expect(graph.x(100)).toBe(346);
  });
  it('shows held correction but leaves offset and delay gaps on rejected samples', () => {
    const rejected = sample(1, 100, false);
    expect(metricValue(rejected, 'offsetNs')).toBeNull();
    expect(metricValue(rejected, 'pathDelayNs')).toBeNull();
    expect(metricValue(rejected, 'correctionPpb')).toBe(-25);
    expect(metricValue({ ...rejected, correctionPpb: NaN }, 'correctionPpb')).toBeNull();
  });
  it('calculates RMS, spread and nearest-rank p95 from accepted finite offsets', () => {
    const result = telemetrySummary([sample(0, -3), sample(1, 4), sample(2, 99, false), sample(3, NaN)])!;
    expect(result.accepted).toBe(2);
    expect(result.missingOrRejected).toBe(2);
    expect(result.meanNs).toBe(.5);
    expect(result.rmsNs).toBeCloseTo(Math.sqrt(12.5));
    expect(result.stddevNs).toBe(3.5);
    expect(result.p95Ns).toBe(4);
    expect(result.lockedPercent).toBe(50);
    expect(telemetrySummary([])).toBeNull();
  });
  it('starts at reported lock, keeps later excursions, and skips previous generations', () => {
    const run = [
      { ...sample(15, 700), generation: 1 },
      { ...sample(30, 162000), generation: 2, state: 'acquiring' as const, runElapsedSeconds: 0 },
      { ...sample(42, 51), generation: 2, runElapsedSeconds: 12 },
      { ...sample(45, 400), generation: 2, state: 'acquiring' as const, runElapsedSeconds: 15 },
    ];
    expect(telemetryStatisticsWindow(run, run, 'auto', 30, {}).basis).toBe('lock');
    expect(telemetryStatisticsWindow(run, run, 'auto', 30, { firstSeconds: 42 }).samples).toEqual(run.slice(2));
    expect(telemetryStatisticsWindow(run, run, 'full', 30).samples).toEqual(run);
    expect(telemetryStatisticsWindow(run.slice(0, 2), run.slice(0, 2), 'auto', 30, {}).basis).toBe('waiting');
  });
  it('measures warm-up from the original run start when early measurements have gone out of retention', () => {
    const run = [
      { ...sample(64, 5000), generation: 2, runElapsedSeconds: 24 },
      { ...sample(71, 70), generation: 2, runElapsedSeconds: 31 },
    ];
    expect(telemetryStatisticsWindow(run, run, 'warmup', 30).samples).toEqual(run.slice(1));
    expect(telemetryStatisticsWindow(run.slice(1), run, 'warmup', 30).samples).toEqual(run.slice(1));
  });
  it('includes both histogram edges without losing counts and centers zero', () => {
    const distribution = offsetDistribution([sample(0, -100), sample(1, 100), sample(2, 0), sample(3, null)]);
    expect(distribution.counts[0]).toBe(1);
    expect(distribution.counts[15]).toBe(1);
    expect(distribution.counts[8]).toBe(1);
    expect(distribution.counts.reduce((a, b) => a + b)).toBe(3);
    expect(() => offsetDistribution([], 0)).toThrow();
  });
  it('produces finite coordinates for empty, constant and isolated samples', () => {
    for (const input of [[], [sample(1)], [sample(1), sample(2)]]) {
      const graph = plotGeometry(input, 'offsetNs');
      expect(Number.isFinite(graph.y(0))).toBe(true);
      expect(graph.max).toBeGreaterThan(graph.min);
      expect(graph.segments.every((s) => s.every((p) => Number.isFinite(p.x) && Number.isFinite(p.y)))).toBe(true);
    }
  });
  it('keeps small negative offsets on a stable zero-centered scale and expands for larger offsets', () => {
    for (const values of [[-1, -2], [2, 4], [-49, 50]]) {
      const graph = plotGeometry(values.map((value, i) => sample(i, value)), 'offsetNs', 50);
      expect([graph.min, graph.max, graph.y(0)]).toEqual([-50, 50, 95]);
    }
    const excursion = plotGeometry([sample(0, -160), sample(1, 3)], 'offsetNs', 50);
    expect(excursion.min).toBe(-excursion.max);
    expect(excursion.max).toBeGreaterThan(160);
    expect(plotGeometry([sample(0, -1)], 'offsetNs').max).toBeLessThan(1);
    expect(plotGeometry([sample(0, -1)], 'pathDelayNs', 50).min).toBeCloseTo(199.88);
  });

  it('reveals delay variation without forcing a distant zero baseline', () => {
    const graph = plotGeometry([{ ...sample(0), pathDelayNs: 50_000 },
      { ...sample(1), pathDelayNs: 50_100 }], 'pathDelayNs');
    expect(graph.min).toBe(49_988);
    expect(Math.abs(graph.y(50_000) - graph.y(50_100))).toBeGreaterThan(120);
  });
});
