import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { TimeStickClient } from '../../../../packages/timestick-client/client';
import { NativePort } from '../../../../packages/timestick-client/port';
import { checkedSysex, decode, put, timingCommand, timingReply, uint } from '../../../../packages/timestick-client/wire';
import { grandmasterTelemetry } from '../../../../packages/timestick-client/gm-wire';

const mac = Uint8Array.of(0xcc, 0x47, 0x92, 0, 0x25, 0x3d);
class DomainPeer {
  domain = 42; supported = true; armed = false; dropped = false; connected = false;
  queue: number[][] = []; operations: number[] = []; sequence = 0;
  heartbeat(domain = this.domain) {
    const b = new Uint8Array(94); put(b, 0, ++this.sequence); b.set(mac, 4); b[11] = domain; put(b, 12, 1);
    this.queue.push([...checkedSysex(2, 16, b)]);
  }
  port = new NativePort(async (method, argument) => {
    const a = JSON.parse(argument); let value: unknown = null;
    if (method === 'uuid') value = 'a1b2c3d4-1111-4222-8333-123456789abc';
    if (method === 'open') { this.connected = true; this.heartbeat(); value = { epoch: 'test-domain', name: 'Time Stick' }; }
    if (method === 'poll') { this.heartbeat(); value = { connected: this.connected, chunks: this.queue.splice(0), overflow: 0 }; }
    if (method === 'close') this.connected = false;
    if (method === 'write') {
      const q = decode(Uint8Array.from(a.bytes))!.raw, op = q[8]; this.operations.push(op);
      if (op === 11 && !this.supported) return 'null';
      if (op === 11 && uint(q, 12) !== 256 && !this.armed) this.domain = uint(q, 12);
      if (op === 11 && this.dropped) return 'null';
      if (op === 2) this.armed = true;
      if (op === 3) this.armed = false;
      const b = new Uint8Array(32); b.set(q.slice(0, 9)); b[10] = this.armed ? 2 : 0; b[11] = 1;
      put(b, 16, 1); b.set(mac, 22); b[28] = this.domain; b[29] = op === 11 ? 159 : 31;
      b[30] = this.armed ? 0 : 1; b[31] = this.armed ? 1 : 0;
      this.queue.push([...checkedSysex(3, 33, b)]);
    }
    return JSON.stringify(value);
  });
}
async function complete<T>(p: Promise<T>, ms = 160) {
  const result = p.then(v => ({ v }), e => ({ e })); await vi.advanceTimersByTimeAsync(ms);
  const r = await result; if ('e' in r) throw r.e; return r.v;
}
beforeEach(() => vi.useFakeTimers()); afterEach(() => vi.useRealTimers());
describe('hardware PTP domain', () => {
  it('encodes domain 0 distinctly from a read-only query and rejects invalid values', () => {
    for (const domain of [0, 42, 255, 256]) {
      const q = decode(timingCommand(1, 2, 11, mac, false, 0, { domain }))!.raw;
      expect(uint(q, 12)).toBe(domain); expect(q[10]).toBe(42);
    }
    for (const domain of [-1, 0.5, 257, NaN]) expect(() => timingCommand(1, 2, 11, mac, false, 0, { domain })).toThrow();
    expect(() => timingCommand(1, 2, 11, mac, true)).toThrow();
  });
  it('queries without changing domain, accepts 0 and 255, and prevents changes during a run', async () => {
    const p = new DomainPeer(), c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(1));
    expect((await complete(c.domain(256))).domainSupported).toBe(true); expect(p.domain).toBe(42);
    for (const domain of [0, 255, 42, 0]) expect((await complete(c.domain(domain))).control?.domain).toBe(domain);
    await complete(c.command(2)); await expect(c.domain(42)).rejects.toThrow('idle'); expect(p.domain).toBe(0);
    await complete(c.command(3)); await c.disconnect();
  });
  it('identifies older firmware as fixed-domain without sending a domain change', async () => {
    const p = new DomainPeer(); p.supported = false;
    const c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(1));
    expect((await complete(c.domain(256), 1800)).domainSupported).toBe(false);
    await expect(c.domain(0)).rejects.toThrow('firmware 75'); expect(p.domain).toBe(42); await c.disconnect();
  });
  it('blocks Start after a lost setting acknowledgment until actual domain is checked', async () => {
    const p = new DomainPeer(), c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(1)); await complete(c.domain(256));
    p.dropped = true; await expect(complete(c.domain(0), 1700)).rejects.toThrow();
    expect(p.domain).toBe(0); await expect(c.command(2)).rejects.toThrow('not confirmed'); expect(p.operations).not.toContain(2);
    p.dropped = false; expect((await complete(c.domain(256))).control?.domain).toBe(0); await complete(c.command(2)); await complete(c.command(3)); await c.disconnect();
  });
  it('decodes the actual domain on normal acknowledgments and grandmaster reports', () => {
    for (const domain of [0, 42, 255]) {
      const ack = new Uint8Array(32); put(ack, 0, 1); put(ack, 4, 2); ack[8] = 1; ack[11] = 1; ack.set(mac, 22); ack[28] = domain; ack[29] = 31; ack[30] = 1;
      expect(timingReply(checkedSysex(3, 33, ack))?.control.domain).toBe(domain);
      const gm = new Uint8Array(94); gm.set(mac, 4); gm[11] = domain; gm[75] = 2; gm[82] = 1;
      expect(grandmasterTelemetry(checkedSysex(3, 34, gm))?.domain).toBe(domain);
    }
  });
});
