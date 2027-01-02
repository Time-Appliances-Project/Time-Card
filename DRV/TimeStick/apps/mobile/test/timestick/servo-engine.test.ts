import { describe, expect, it } from 'vitest';
import { AppServoEngine } from '../../../../packages/timestick-client/servo-engine';
import { defaultAppServo, validateAppServo } from '../../../../packages/timestick-client/app-servo';
import { correctionAddend } from '../../../../packages/timestick-client/wire';
import golden from './fixtures/app-servo-apple-v1.json';

describe('portable app servo', () => {
  it('matches the existing Apple controllers at 1 and 4 Hz, including quantized readback and application delay', () => {
    for (const run of golden) {
      const engine = new AppServoEngine(validateAppServo(run.config));
      for (const row of run.rows) {
        expect(engine.propose(row.time, row.offset, 1 / run.rate), `${run.config.kind} ${run.rate} Hz at ${row.time}`).toBe(row.ppb);
        engine.acknowledge(row.ppb, row.addend, row.delay); expect(engine.effectivePpb).toBeCloseTo(row.effectivePpb, 8);
      }
    }
  });
  it('keeps a rejected proposal from changing the committed controller', () => {
    const committed = new AppServoEngine(defaultAppServo), proposal = committed.fork();
    const ppb = proposal.propose(0, 1000, 1);
    expect(() => proposal.acknowledge(ppb + 1, correctionAddend(ppb + 1), 0)).toThrow('readback');
    expect(committed.appliedPpb).toBe(0); expect(committed.fork().propose(0, 1000, 1)).toBe(ppb);
    proposal.acknowledge(ppb, correctionAddend(ppb), 0);
    expect(() => proposal.propose(0, 1000, 1)).toThrow('non-monotonic');
  });
  it('rejects invalid measurements and bounds corrections and individual steps', () => {
    for (const kind of ['pi', 'linreg', 'kalman', 'adaptive'] as const) {
      const engine = new AppServoEngine({ ...defaultAppServo, kind });
      for (const offset of [NaN, Infinity, 1000001]) expect(() => engine.fork().propose(0, offset, 1)).toThrow();
      const ppb = engine.propose(0, 1000000, 0.25); expect(Math.abs(ppb)).toBeLessThanOrEqual(10000);
      engine.acknowledge(ppb, correctionAddend(ppb), 2000000000);
      expect(() => engine.fork().propose(3, 0, 1)).toThrow('stale');
    }
  });
});
