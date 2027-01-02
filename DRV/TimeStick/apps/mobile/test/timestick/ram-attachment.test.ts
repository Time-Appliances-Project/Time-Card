import { describe, expect, it } from 'vitest';
import { waitForRAMBootstrap } from '../../src/features/timestick/ram-attachment';
const stick = (id: number) => ({ id, name: 'AX88279A' });
function fixture(frames: { id: number; name: string }[][]) {
  let time = 0, index = 0, cancelled = false;
  return { options: { sources: async () => frames[Math.min(index++, frames.length - 1)],
    cancelled: () => cancelled, now: () => time, wait: async (ms: number) => { time += ms; } },
  cancel: () => { cancelled = true; }, calls: () => index };
}
describe('RAM bootstrap reconnect waiting', () => {
  it('waits for removal before accepting a reused CoreMIDI ID', async () => {
    const f = fixture([[stick(1)], [stick(1)], [], [stick(1)]]);
    await expect(waitForRAMBootstrap(f.options)).resolves.toBe(1);
    expect(f.calls()).toBe(4);
  });
  it('accepts a new endpoint and ignores unrelated instruments', async () => {
    const keyboard = { id: 9, name: 'Keyboard' };
    const f = fixture([[keyboard], [keyboard, stick(2)]]);
    await expect(waitForRAMBootstrap(f.options)).resolves.toBe(2);
  });
  it('refuses ambiguous connections without selecting a device', async () => {
    const f = fixture([[], [stick(1), stick(2)]]);
    await expect(waitForRAMBootstrap(f.options)).rejects.toThrow('More than one');
  });
  it('never selects an existing connection and expires after two minutes', async () => {
    const f = fixture([[stick(1)]]);
    await expect(waitForRAMBootstrap(f.options)).rejects.toThrow('No new Time Stick');
  });
  it('checks cancellation after asynchronous enumeration', async () => {
    const f = fixture([[], [stick(1)]]), read = f.options.sources;
    f.options.sources = async () => { const result = await read(); if (result.length) f.cancel(); return result; };
    await expect(waitForRAMBootstrap(f.options)).rejects.toThrow('cancelled');
  });
  it('rejects a regressing clock', async () => {
    const f = fixture([[]]); let ticks = 0;
    f.options.now = () => ticks++ === 0 ? 100 : 99;
    await expect(waitForRAMBootstrap(f.options)).rejects.toThrow('No new Time Stick');
  });
  it('can select the sole already-connected stick for an explicit automatic load', async () => {
    const f = fixture([[{ id: 9, name: 'Keyboard' }, stick(4)]]);
    await expect(waitForRAMBootstrap({ ...f.options, acceptExisting: true })).resolves.toBe(4);
    expect(f.calls()).toBe(1);
  });
  it('refuses multiple existing sticks instead of choosing by enumeration order', async () => {
    const f = fixture([[stick(1), stick(2)]]);
    await expect(waitForRAMBootstrap({ ...f.options, acceptExisting: true })).rejects.toThrow('More than one');
  });
  it('retries late network discovery and never repeats an acknowledged handoff', async () => {
    let time = 0, probes = 0, acknowledgedAt = -1;
    const id = await waitForRAMBootstrap({ sources: async () => acknowledgedAt >= 0 && time - acknowledgedAt >= 2000 ? [stick(7)] : [],
      cancelled: () => false, now: () => time, wait: async ms => { time += ms; }, acceptExisting: true,
      requestBootstrap: async () => { probes++; if (probes < 3) return false; acknowledgedAt = time; return true; } });
    expect(id).toBe(7); expect(probes).toBe(3);
  });
  it('bounds an acknowledged handoff and does not retry a rejected handoff', async () => {
    const f = fixture([[]]); let probes = 0;
    await expect(waitForRAMBootstrap({ ...f.options, timeoutMilliseconds: 300_000,
      requestBootstrap: async () => { probes++; return true; } })).rejects.toThrow('initial device setup is required; reconnecting alone cannot install the missing loader');
    expect(probes).toBe(1); expect(f.options.now()).toBeLessThan(16_000);
    const g = fixture([[]]); probes = 0;
    await expect(waitForRAMBootstrap({ ...g.options, requestBootstrap: async () => { probes++; throw new Error('Reset not acknowledged'); } })).rejects.toThrow('Reset not acknowledged');
    expect(probes).toBe(1);
  });
  it('accepts MIDI appearing during read-only discovery without another handoff attempt', async () => {
    const f = fixture([[], [], [stick(5)]]); let probes = 0;
    await expect(waitForRAMBootstrap({ ...f.options, acceptExisting: true,
      requestBootstrap: async () => { probes++; return false; } })).resolves.toBe(5);
    expect(probes).toBe(1);
  });
  it('reports a bounded Ethernet handoff failure with recovery instructions', async () => {
    const f = fixture([[]]);
    await expect(waitForRAMBootstrap({ ...f.options, timeoutMilliseconds: 15_000,
      timeoutMessage: 'The loader did not appear. Reconnect Time Stick.' })).rejects.toThrow('The loader did not appear');
    expect(f.options.now()).toBe(15_000);
  });
  it('can wait five minutes without requiring a rushed reconnect', async () => {
    let time = 0;
    const options = { sources: async () => time > 120_000 ? [stick(3)] : [], cancelled: () => false,
      now: () => time, wait: async (ms: number) => { time += ms; }, acceptExisting: true, timeoutMilliseconds: 300_000 };
    await expect(waitForRAMBootstrap(options)).resolves.toBe(3);
    expect(time).toBeGreaterThan(120_000);
    await expect(waitForRAMBootstrap({ ...options, timeoutMilliseconds: Infinity })).rejects.toThrow('Invalid');
  });
});
