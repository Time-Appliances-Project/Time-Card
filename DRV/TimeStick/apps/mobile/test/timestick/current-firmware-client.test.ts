import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { NativePort } from '../../../../packages/timestick-client/port';
import { TimeStickClient } from '../../../../packages/timestick-client/client';
import { checkedSysex, correctionAddend, decode, integer, put, timingCommand, timingReply, uint } from '../../../../packages/timestick-client/wire';
import { defaultAppServo } from '../../../../packages/timestick-client/app-servo';
const mac = Uint8Array.of(0xcc, 0x47, 0x92, 0, 0x2b, 0x75);
class CurrentPeer {
  queue: number[][] = []; writes: Uint8Array[] = []; guards: number[][] = [];
  connected = false; armed = false; profile = 1; generation = 1; rate = 1; sequence = 0;
  correctionResult = 0; wrongCorrection = false; dropCorrection = false; startPhase = 2; dropStop = false; stored: unknown = null;
  add(wire: Uint8Array) { this.queue.push([...wire]); }
  telemetry(exchange = false, nanos = 0, generation = this.generation, domain = 42) {
    const b = new Uint8Array(94); put(b, 0, ++this.sequence); b.set(mac, 4); b[10] = exchange ? 31 : 1; b[11] = domain; put(b, 12, generation); put(b, 16, 100); put(b, 22, nanos);
    if (exchange) {
      put(b, 26, this.sequence, 2); put(b, 28, this.sequence, 2);
      for (const at of [30, 40, 50, 60]) { put(b, at, 100); put(b, at + 6, nanos); }
      put(b, 70, 1000 * 131072); put(b, 78, 2000 * 131072); put(b, 90, 0x80000000);
    }
    this.add(checkedSysex(2, 16, b));
  }
  gm() {
    const b = new Uint8Array(94); put(b, 0, ++this.sequence); b.set(mac, 4); b[10] = 1; b[11] = 42; put(b, 12, this.generation); put(b, 16, 100);
    b[74] = this.armed ? 2 : 0; b[75] = 2; b[80] = this.armed ? 15 : 0; b[82] = this.armed ? 0 : 1; b[83] = +this.armed; this.add(checkedSysex(3, 34, b));
  }
  port = new NativePort(async (method, json) => {
    const a = JSON.parse(json); let value: unknown = null;
    if (method === 'open') { this.connected = true; this.telemetry(); value = { epoch: 'test', name: 'Time Stick 00002B75' }; }
    if (method === 'uuid') value = 'a1b2c3d4-1111-4222-8333-123456789abc';
    if (method === 'poll') value = { connected: this.connected, chunks: this.queue.splice(0), overflow: 0, reason: 'Time Stick was unplugged.' };
    if (method === 'guard') this.guards = a.frames;
    if (method === 'close') this.connected = false;
    if (method === 'saveServoConfig') this.stored = a.config;
    if (method === 'loadServoConfig') value = this.stored;
    if (method === 'write') {
      const wire = Uint8Array.from(a.bytes); this.writes.push(wire); const q = decode(wire)!.raw, op = q[8];
      if (op === 2) { this.armed = true; this.profile = q[9]; this.generation++; }
      if (op === 3) this.armed = false;
      if (op === 5 && uint(q, 12)) this.rate = uint(q, 12);
      const b = new Uint8Array(op === 7 ? 44 : 32); b.set(q.slice(0, 9)); b[9] = op === 7 ? this.correctionResult : 0;
      b[10] = op === 2 ? this.startPhase : this.armed ? 2 : 9; b[11] = this.profile; put(b, 16, this.generation); b[20] = op === 5 ? this.rate : this.armed ? 15 : 0;
      b.set(mac, 22); b[28] = 42; b[29] = op === 5 ? 63 : op >= 6 ? 95 : 31; b[30] = this.armed ? 0 : 1; b[31] = +this.armed;
      if (op === 7) { const ppb = Number(integer(q, 12, 4, true)) + (this.wrongCorrection ? 1 : 0); put(b, 32, ppb >>> 0); put(b, 36, correctionAddend(ppb)); put(b, 40, 1000000); }
      if ((op !== 7 || !this.dropCorrection) && (op !== 3 || !this.dropStop)) this.add(checkedSysex(3, 33, b));
    }
    return JSON.stringify(value);
  });
}
async function complete<T>(promise: Promise<T>, ms = 200) {
  const outcome = promise.then(v => ({ v }), e => ({ e })); await vi.advanceTimersByTimeAsync(ms); const result = await outcome; if ('e' in result) throw result.e; return result.v;
}
async function ready() {
  const peer = new CurrentPeer(), client = new TimeStickClient(peer.port, undefined, { persistServo: true });
  await client.connect(1); await complete(client.command(1)); await complete(client.rate(0)); await complete(client.configureServo({})); return { peer, client };
}
beforeEach(() => vi.useFakeTimers()); afterEach(() => vi.useRealTimers());
describe('current firmware portable controls', () => {
  it('accepts an armed phase-zero Start and waits for Ethernet negotiation', async () => {
    const { peer: p, client: c } = await ready(); p.startPhase = 0;
    await complete(c.command(2)); await vi.advanceTimersByTimeAsync(12000);
    expect(c.status().appServo?.state).toBe('waiting'); expect(p.armed).toBe(true);
    p.telemetry(true); await vi.advanceTimersByTimeAsync(160);
    expect(c.status().appServo).toMatchObject({ state: 'running', acknowledgedCorrections: 1 });
    await complete(c.command(3)); await c.disconnect();
  });
  it.each([false, true])('stops after an invalid Start and retains uncertain cleanup when Stop is lost: %s', async dropStop => {
    const { peer: p, client: c } = await ready(); p.startPhase = 9; p.dropStop = dropStop;
    await expect(complete(c.command(2), 1800)).rejects.toThrow('Start was not armed');
    expect(p.writes.filter(w => decode(w)!.raw[8] === 2)).toHaveLength(1);
    expect(p.writes.filter(w => decode(w)!.raw[8] === 3)).toHaveLength(1);
    expect(p.writes.filter(w => decode(w)!.raw[8] === 4)).toHaveLength(0);
    expect(c.status().mayOwnActiveRun).toBe(dropStop);
    if (dropStop) expect(c.status().shutdownError).toContain('timed out');
    await c.disconnect();
  });
  it('negotiates firmware71, applies a configured app servo, then selects grandmaster explicitly', async () => {
    const { peer: p, client: c } = await ready();
    expect(c.status().control?.dualRoleSupported).toBe(true); expect(c.status().appServo?.availability).toBe('available');
    await complete(c.configureServo({ ...defaultAppServo, kind: 'kalman' })); expect(p.stored).toMatchObject({ kind: 'kalman' });
    await complete(c.rate(4)); await complete(c.command(2)); expect(p.profile).toBe(3);
    p.telemetry(true); await vi.advanceTimersByTimeAsync(160);
    expect(c.status().appServo).toMatchObject({ state: 'running', acknowledgedCorrections: 1 });
    const correction = decode(p.writes.find(w => decode(w)!.raw[8] === 7)!)!.raw;
    expect(uint(correction, 22)).toBe(p.generation); expect(uint(correction, 26)).toBe(p.sequence * 65537);
    await complete(c.command(3)); p.telemetry(); await vi.advanceTimersByTimeAsync(40);
    await c.selectRole('grandmaster'); await complete(c.command(2)); expect(p.profile).toBe(2); p.gm(); await vi.advanceTimersByTimeAsync(80);
    expect(c.status().grandmaster?.uniqueSnapshots).toBe(1); expect(c.status().receiving).toBe(true);
    await complete(c.command(3)); expect(c.status().mayOwnActiveRun).toBe(false);
    expect(JSON.parse(c.exportRun().json)).toMatchObject({ appServoRuns: [{ config: { kind: 'kalman' } }], grandmaster: { uniqueSnapshots: 1 } }); await c.disconnect();
  });
  it.each(['pi', 'linreg', 'kalman', 'adaptive'] as const)('runs %s from device timestamps without repeating a correction', async kind => {
    const { peer: p, client: c } = await ready(); await complete(c.configureServo({ ...defaultAppServo, kind })); await complete(c.command(2));
    p.telemetry(true); const duplicate = [...p.queue[0]]; await vi.advanceTimersByTimeAsync(160); p.queue.push(duplicate); await vi.advanceTimersByTimeAsync(80);
    expect(c.status().appServo?.acknowledgedCorrections).toBe(1); expect(c.status().repeatedMeasurements).toBe(1);
    p.telemetry(true, 250000000); await vi.advanceTimersByTimeAsync(160); expect(c.status().appServo?.acknowledgedCorrections).toBe(2);
    await complete(c.command(3)); await c.disconnect();
  });
  it('stops after a mismatched correction without committing it', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.wrongCorrection = true; p.telemetry(true); await vi.advanceTimersByTimeAsync(200);
    expect(c.status().appServo).toMatchObject({ state: 'failed', acknowledgedCorrections: 0 }); expect(p.armed).toBe(false); await c.disconnect();
  });
  it('retries only the exact lost correction and stops if its receipt stays missing', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.dropCorrection = true; p.telemetry(true); await vi.advanceTimersByTimeAsync(1400);
    const writes = p.writes.filter(w => decode(w)!.raw[8] === 7); expect(writes).toHaveLength(2); expect(writes[0]).toEqual(writes[1]);
    expect(c.status().appServo?.state).toBe('failed'); expect(p.armed).toBe(false); await c.disconnect();
  });
  it('discards a stale-sample refusal and processes the next measurement', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.correctionResult = 4; p.telemetry(true); await vi.advanceTimersByTimeAsync(160);
    expect(c.status().appServo?.acknowledgedCorrections).toBe(0); expect(p.armed).toBe(true);
    p.correctionResult = 0; p.telemetry(true, 250000000); await vi.advanceTimersByTimeAsync(160); expect(c.status().appServo?.acknowledgedCorrections).toBe(1);
    await complete(c.command(3)); await c.disconnect();
  });
  it('stops on missing current-generation measurements', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.telemetry(true, 0, p.generation - 1); p.telemetry(true, 0, p.generation, 17); await vi.advanceTimersByTimeAsync(20200);
    expect(c.status().appServo?.state).toBe('failed'); expect(p.armed).toBe(false); expect(p.writes.filter(w => decode(w)!.raw[8] === 7)).toHaveLength(0); await c.disconnect();
  });
  it('stops within two seconds of lost measurements after the first valid sample', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.telemetry(true); await vi.advanceTimersByTimeAsync(160);
    expect(c.status().appServo?.acknowledgedCorrections).toBe(1);
    p.telemetry(true, 0, p.generation - 1); p.telemetry(true, 0, p.generation, 17); await vi.advanceTimersByTimeAsync(2100);
    expect(c.status().appServo?.state).toBe('failed'); expect(p.armed).toBe(false); await c.disconnect();
  });
  it('retains ownership after unplug and requires explicit cleanup after reconnect', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.connected = false; await vi.advanceTimersByTimeAsync(80);
    expect(c.status()).toMatchObject({ connected: false, mayOwnActiveRun: true, shutdownError: expect.stringContaining('unplugged') });
    await c.connect(1); await expect(c.command(2)).rejects.toThrow('Stop'); await complete(c.command(3)); expect(c.status().mayOwnActiveRun).toBe(false); await c.disconnect();
  });
  it('waits for an in-flight correction and stops when the workspace disconnects', async () => {
    const { peer: p, client: c } = await ready(); await complete(c.command(2)); p.dropCorrection = true; p.telemetry(true); await vi.advanceTimersByTimeAsync(40);
    expect(c.status().commandBusy).toBe(true); await complete(c.disconnect(), 1500);
    expect(c.status().connected).toBe(false); expect(p.armed).toBe(false);
  });
  it('rejects malformed rate, generation and correction readback', () => {
    expect(() => timingCommand(1, 1, 7, mac, false, 0, { profile: 3 })).toThrow();
    expect(() => timingCommand(1, 1, 5, mac, false, 0, { rate: 3 })).toThrow();
    expect(() => timingCommand(1, 1, 7, mac, false, 1, { profile: 3, correction: 100001 })).toThrow();
    const b = new Uint8Array(44); b[8] = 7; b[11] = 3; b.set(mac, 22); b[28] = 42; b[29] = 95; b[31] = 1;
    put(b, 36, 0x80000000); expect(timingReply(checkedSysex(3, 33, b))).not.toBeNull(); b[36] ^= 1; expect(timingReply(checkedSysex(3, 33, b))).toBeNull();
  });
});
