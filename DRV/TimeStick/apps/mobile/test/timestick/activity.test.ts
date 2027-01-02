import { describe, expect, it } from 'vitest';
import { timeStickActivityAllowsWork } from '../../src/features/timestick/activity';

describe('Time Stick desktop activity', () => {
  it('keeps monitoring when a Mac window loses focus and stops on actual backgrounding', () => {
    expect(['active', 'inactive', 'active', 'background'].map(state => timeStickActivityAllowsWork(state, true)))
      .toEqual([true, true, true, false]);
  });

  it('retains the phone suspension policy and never treats an unknown state as permission to run', () => {
    for (const desktop of [false, true]) {
      for (const state of [null, 'unknown', 'extension']) expect(timeStickActivityAllowsWork(state, desktop)).toBe(false);
    }
    expect(['active', 'inactive', 'background'].map(state => timeStickActivityAllowsWork(state, false)))
      .toEqual([true, false, false]);
  });
});
