import { expect, it } from 'vitest';
import { defaultConfig } from '../../src/features/timestick/model';
import { runContest } from '../../../../packages/timing-lab/contest';

it('repeats the exact contest and ignores participant-controlled qualification limits', () => {
  const servo = defaultConfig().servo, first = runContest(servo);
  expect(runContest(servo)).toEqual(first);
  expect(runContest({ ...servo, lockThresholdNs: 1e9, outlierNs: 1e9, maxPpb: 1e8, holdoverSeconds: 3600 }).metrics).toEqual(first.metrics);
  expect(first.metrics.rmsNs).toBeGreaterThan(100);
  expect(first.metrics.acquisitionSeconds).toBe(25);
  expect(first.metrics.recoverySeconds).toBe(24);
  expect(first.metrics.eligible).toBe(true);
});

it('makes tuning matter and refuses unsupported algorithms', () => {
  const servo = defaultConfig().servo;
  expect(runContest({ ...servo, kind: 'kalman' }).metrics.rmsNs).not.toEqual(runContest(servo).metrics.rmsNs);
  expect(() => runContest({ ...servo, kind: 'unverified' })).toThrow();
});
