import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { constants, createHash, createPublicKey, verify } from 'node:crypto';
import { TimeStickClient } from '../../../../packages/timestick-client/client';
import { base64, NativePort } from '../../../../packages/timestick-client/port';
import { checkedSysex, correctionAddend, crc32, decode, MIDIFramer, put, sysex, telemetry, uint } from '../../../../packages/timestick-client/wire';
import { defaultAppServo } from '../../../../packages/timestick-client/app-servo';
import { gnssCommand } from '../../../../packages/timestick-client/gnss-wire';
import { ioCommand, ppsValue } from '../../../../packages/timestick-client/shared-io';
import { defaultPPSEdge, ppsEdgeChoices, ppsEdgeLabel } from '../../../../packages/timestick-client/pps-polarity';
import { MidiPort, type MidiDevices } from '../../../timestick/src/midi-port';
import { applyPPS, connect, controller } from '../../../timestick/src/timing';
import { TimeStick } from '../../../timestick/src/developer-api';
import { updatePacket, updateReply } from '../../../../packages/timestick-client/update-wire';
import { ramFirmwareTrust } from '../../../../packages/timestick-firmware/ram-package';
import { decodeRAMAuth, ramAuthPacket } from '../../../../packages/timestick-client/ram-auth';
import golden from './fixtures/signed-ram-v1.json';
const mac = Uint8Array.of(0xcc, 0x47, 0x92, 0, 0x30, 0x75);
function row(exchange = false) {
  const b = new Uint8Array(94); b.set(mac, 4); b[10] = exchange ? 31 : 1; b[11] = 42; put(b, 12, 7);
  if (exchange) { for (const at of [30, 40, 50, 60]) put(b, at, 100); put(b, 26, 5, 2); put(b, 28, 6, 2); put(b, 90, 1000); }
  return checkedSysex(2, 16, b);
}
class Peer {
  queue: number[][] = []; writes: Uint8Array[] = []; guards: number[][] = []; armed = false; connected = false; caps = 7; dropOp = 0; wrongIdentity = false; generation = 7; saved = 0;
  manifest = new Uint8Array(54); ramOffset = 0; dropActivation = false; updaterMAC = mac;
  pps = 0; ppsPulse = 0; ioGeneration = 0; ioOwned = false; ioIdentifies = 0; captureSequence = 0; dropCapture = false;
  appServo = false; timingProfile = 1; linkTimedOut = false;
  port = new NativePort(async (method, encoded) => {
    const a = JSON.parse(encoded); let value: unknown = null;
    if (method === 'sources') value = [{ id: 1, name: 'Time Stick' }];
    if (method === 'open') { this.connected = true; this.queue.push(Array.from(row())); value = { epoch: 'connection-1', name: 'Time Stick' }; }
    if (method === 'uuid') value = 'a1b2c3d4-1111-4222-8333-123456789abc';
    if (method === 'poll') { value = { connected: this.connected, chunks: this.queue.splice(0), overflow: 0 }; }
    if (method === 'guard') this.guards = a.frames;
    if (method === 'close') this.connected = false;
    if (method === 'saveRun') this.saved++;
    if (method === 'sha256') value = createHash('sha256').update(Buffer.from(a.bytesBase64, 'base64')).digest('hex');
    if (method === 'write') {
      const wire = Uint8Array.from(a.bytes as number[]); this.writes.push(wire); const d = decode(wire)!;
      if (d.version === 3) {
        const q = d.raw; const op = q[8]; if (op === 2) { this.armed = true; this.timingProfile = this.appServo ? q[9] : 1; }
        if (op === 3) { this.armed = false; this.ioOwned = false; this.pps = 0; }
        const b = new Uint8Array(32); put(b, 0, uint(q, 0) + (this.wrongIdentity ? 1 : 0)); put(b, 4, uint(q, 4)); b[8] = op; b[10] = this.armed ? 2 : 0; b[11] = 1; put(b, 16, this.generation); b[20] = this.armed ? 15 : 0; b.set(mac, 22); b[28] = 42; b[29] = this.caps; b[30] = this.armed ? 0 : 1; b[31] = this.armed ? 1 : 0;
        if (op === 4 && this.linkTimedOut) {
          this.armed = false;
          b[10] = 9; b[30] = 1; b[31] = 0;
          put(b, 12, 2);
        }
        let reply = b;
        if (this.appServo) {
          b[11] = this.timingProfile;
          b[29] = op === 6 || op === 7 ? 95 : 31;
          if (op === 7) {
            reply = new Uint8Array(44); reply.set(b);
            const ppb = uint(q, 12) | 0;
            put(reply, 32, ppb >>> 0); put(reply, 36, correctionAddend(ppb));
          }
        }
        if (op !== this.dropOp) this.queue.push(Array.from(checkedSysex(3, 33, reply)));
      } else if (d.version === 6 && d.kind === 0x40) {
        const q = d.raw, op = q[8];
        if ([1, 3, 4, 5].includes(op)) {
          const accepted = op === 1 || this.ioOwned;
          if (op === 1) { this.ioOwned = true; this.ioIdentifies++; }
          if (accepted && op === 5) {
            const setting = uint(q, 12);
            this.pps = (setting & 3) ? setting : this.pps & ~3;
            this.ioGeneration++;
          }
          if (accepted && op === 3) this.pps = 0;
          const b = new Uint8Array(80); b.set(q.slice(0, 9)); b[9] = accepted ? 0 : 3;
          b[11] = 1; b.set(mac, 32); b[40] = 1; b[77] = 7; b[78] = 31;
          b[48] = this.pps & 3; b[49] = this.pps >> 2 & 1; b[50] = this.pps >> 3 & 1;
          put(b, 28, this.ioGeneration); put(b, 42, b[48] ? 15 : 0, 2);
          if (b[48] && this.ppsPulse) {
            b[51] = 1;
            put(b, 52, this.ppsPulse);
            put(b, 56, 42);
            put(b, 60, 100 + this.ppsPulse);
          }
          this.queue.push([...checkedSysex(6, 0x41, b)]);
        } else if (op === 9 && this.ioOwned && !this.dropCapture) {
          const b = new Uint8Array(88); b.set(q.slice(0, 9)); b.set(mac, 10); put(b, 20, 15); put(b, 24, 1); put(b, 28, ++this.captureSequence);
          put(b, 36, 7); put(b, 40, 1); put(b, 44, 1); put(b, 52, 100); put(b, 64, 2000); put(b, 68, 100);
          put(b, 76, 0x1000000); put(b, 80, 0x1000000); put(b, 84, 1);
          this.queue.push([...checkedSysex(6, 0x44, b)]);
        }
      } else if (d.version === 4 && d.kind === 0x30) {
        const body = new Uint8Array(278); body[0] = 2; body[2] = 2; body.set(this.updaterMAC, 32);
        const response = new Uint8Array(36 + body.length); response.set(d.raw.slice(0, 32)); response[5] = 1;
        put(response, 6, body.length, 2); response.set(body, 32); put(response, response.length - 4, crc32(response.slice(0, -4)));
        this.queue.push(Array.from(sysex(4, 0x30, response)));
      } else if (d.version === 5 && d.raw[0] === 84) {
        const q = d.raw, op = q[4], body = new Uint8Array(op === 1 ? 64 : 6);
        if (op === 1) { body.set([1, 0, 128, 0], 6); body.set(this.manifest, 10); }
        if (op === 2) body[1] = 1;
        if (op === 3) { this.ramOffset = uint(q, 32) + q.length - 40; body[1] = 1; put(body, 2, this.ramOffset); }
        if (op === 4 || op === 5) { body[1] = op === 4 ? 2 : 3; put(body, 2, this.ramOffset); }
        if (op === 6) body[1] = 4;
        const response = new Uint8Array(36 + body.length); response.set(q.slice(0, 32)); response[5] = 1; put(response, 6, body.length, 2); response.set(body, 32); put(response, response.length - 4, crc32(response.slice(0, -4)));
        if (!(op === 5 && this.dropActivation)) this.queue.push(Array.from(sysex(5, 64, response)));
      }
    }
    return JSON.stringify(value);
  });
}
async function complete<T>(promise: Promise<T>, ms = 200) { const outcome = promise.then(v => ({ v }), e => ({ e })); await vi.advanceTimersByTimeAsync(ms); const result = await outcome; if ('e' in result) throw result.e; return result.v; }

function midiDevices(peer: Peer, attach?: (receive: (bytes: Uint8Array) => void) => void): MidiDevices {
  let receive: (bytes: Uint8Array) => void;
  const device = { online: () => true, close: () => undefined };
  return () => ({
    inputs: [{ name: 'Time Stick', open: async handler => {
      receive = handler;
      attach?.(receive);
      receive(row());
      return device;
    }}],
    outputs: [{ open: async () => ({ ...device, send(bytes) {
      void peer.port.call('write', { bytes: Array.from(bytes) }).then(() => {
        for (const reply of peer.queue.splice(0)) receive(Uint8Array.from(reply));
      });
    }}) }],
  });
}

beforeEach(() => vi.useFakeTimers()); afterEach(() => vi.useRealTimers());
describe('Time Stick developer API', () => {
  it('runs a bounded custom servo, streams device timestamps and verifies PPS cleanup', async () => {
    const peer = new Peer();
    peer.appServo = true;
    let feed!: (bytes: Uint8Array) => void;
    const stick = new TimeStick(midiDevices(peer, receive => { feed = receive; }));
    const abort = new AbortController();
    const create = vi.fn();
    const propose = vi.fn(() => 20_000);
    const acknowledge = vi.fn();
    try {
      expect(await stick.list()).toEqual([{ id: 1, name: 'Time Stick' }]);
      await complete(stick.connect(1));
      await complete(stick.start({
        role: 'follower',
        servo: {
          name: 'Bench P servo',
          limits: { maxPpb: 500, maxStepPpb: 40 },
          create: () => { create(); return { propose, acknowledge }; },
        },
      }), 500);
      await stick.waitUntilRunning();
      expect(create).toHaveBeenCalledTimes(1);
      feed(row(true));
      await vi.advanceTimersByTimeAsync(140);
      expect(propose).toHaveBeenCalledWith(expect.objectContaining({ intervalSeconds: 1, appliedPpb: 0, exchange: expect.objectContaining({ t3: expect.objectContaining({ seconds: '100' }) }) }));
      expect(acknowledge).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ requestedPpb: 40, acknowledgedPpb: 40 }));

      peer.ppsPulse = 1;
      expect(await complete(stick.setPPS({ mode: 'input' }))).toMatchObject({ pps: { mode: 'input', connector: 'ufl', polarity: 1 } });
      const events = stick.events({ signal: abort.signal });
      expect(await complete(events.next())).toMatchObject({ value: { type: 'ptp-exchange', record: { generation: 7 } } });
      expect(await complete(events.next())).toMatchObject({ value: { type: 'pps-edge', edge: 'rising', sample: { pulse: 1, seconds: '101', nanoseconds: 42 } } });
      peer.ppsPulse = 3;
      await vi.advanceTimersByTimeAsync(430);
      expect(await complete(events.next())).toEqual({ value: { type: 'gap', stream: 'pps-edge', missed: 1 }, done: false });
      expect(await complete(events.next())).toMatchObject({ value: { type: 'pps-edge', sample: { pulse: 3 } } });
      abort.abort();
      expect((await events.next()).done).toBe(true);
      expect(stick.ppsCSV()).toContain('1,101,42');
      expect(await complete(stick.setPPS({ mode: 'output', edge: 'falling' }))).toMatchObject({ pps: { mode: 'output', polarity: 0 } });
      expect(await complete(stick.setPPS({ mode: 'off' }))).toMatchObject({ pps: { mode: 'off' } });
      await complete(stick.stop());
      expect(stick.report()).toMatchObject({ hardwareShutdownVerified: true, appServoRuns: [{ customServoName: 'Bench P servo' }] });
    } finally { await complete(stick.disconnect(), 600); }
  });

  it('stops a custom servo on a non-finite correction without writing it to the stick', async () => {
    const peer = new Peer();
    peer.appServo = true;
    let feed!: (bytes: Uint8Array) => void;
    const stick = new TimeStick(midiDevices(peer, receive => { feed = receive; }));
    try {
      await stick.list();
      await complete(stick.connect(1));
      await complete(stick.start({
        role: 'follower',
        servo: { name: 'Invalid correction', create: () => ({ propose: () => Number.NaN }) },
      }), 500);
      feed(row(true));
      await vi.advanceTimersByTimeAsync(200);
      expect(stick.status().appServo).toMatchObject({ state: 'failed', acknowledgedCorrections: 0 });
      expect(peer.writes.map(frame => decode(frame)!.raw[8])).not.toContain(7);
      expect(stick.report().hardwareShutdownVerified).toBe(true);
    } finally { await complete(stick.disconnect(), 600); }
  });
});

describe('portable USB timing client', () => {
  it('records the first acknowledged servo lock and retains it after the offset leaves the threshold', async () => {
    const p = new Peer(), client = new TimeStickClient(p.port, undefined, { sharedIO: true });
    p.appServo = true;
    await client.connect(1); await complete(client.command(1));
    await complete(client.configureServo({ ...defaultAppServo, kind: 'linreg', lockSamples: 1 }));
    await complete(client.command(2));
    const first = decode(row(true))!.raw.slice(0, 94);
    put(first, 0, 1);
    p.queue.push(Array.from(checkedSysex(2, 16, first)));
    await vi.advanceTimersByTimeAsync(140);
    expect(client.status().appServo).toMatchObject({ withinThreshold: true, acknowledgedCorrections: 1 });
    expect(client.status().appServoRuns).toMatchObject([{ recordsLock: true, firstLockSeconds: 0 }]);
    const pps = { operation: 'pps', connector: 'ufl', polarity: 1 } as const;
    expect(await complete(client.gnssCommand({ ...pps, mode: 'output' }))).toMatchObject({ pps: { mode: 'output', polarity: 1 } });
    const next = first.slice();
    put(next, 0, 2); put(next, 26, 6, 2); put(next, 50, 101); put(next, 70, 200 * 131072);
    p.queue.push(Array.from(checkedSysex(2, 16, next)));
    await vi.advanceTimersByTimeAsync(140);
    expect(client.status().appServo).toMatchObject({ withinThreshold: false, acknowledgedCorrections: 2 });
    expect(client.status().gnss?.pps?.mode).toBe('output');
    expect(await complete(client.gnssCommand({ ...pps, mode: 'off' }))).toMatchObject({ pps: { mode: 'off' } });
    expect(client.status().control).toMatchObject({ armed: true, profile: 'AppServo', generation: 7 });
    expect(JSON.parse(client.exportRun().json).appServoRuns[0].firstLockSeconds).toBe(0);
    await complete(client.command(3)); await client.disconnect();
  });

  it('allows PPS on the running clock, renews its lease and verifies cleanup on PTP Stop', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port, undefined, { sharedIO: true });
    await c.connect(1); await complete(c.command(1));
    await complete(c.gnssCommand({ operation: 'identify' }));
    const request = { operation: 'pps', mode: 'input', connector: 'ufl', polarity: 0 } as const;
    await expect(c.gnssCommand(request)).rejects.toThrow('Start PTP');
    await complete(c.command(2));
    expect(await complete(c.gnssCommand(request))).toMatchObject({ mayOwnIO: true, pps: { mode: 'input', connector: 'ufl' } });
    expect(p.ioIdentifies).toBe(2);
    p.ppsPulse = 1;
    await vi.advanceTimersByTimeAsync(800);
    expect(c.status().gnss?.ppsHistory?.samples).toEqual([{ pulse: 1, seconds: '101', nanoseconds: 42 }]);
    p.ppsPulse = 2;
    await vi.advanceTimersByTimeAsync(800);
    expect(c.status().gnss?.ppsHistory?.samples.map(sample => sample.pulse)).toEqual([1, 2]);
    expect(c.status().gnss?.error).toBeUndefined();
    expect(p.writes.some(w => { const d = decode(w)!; return d.version === 6 && d.raw[8] === 4; })).toBe(true);
    await complete(c.command(3));
    expect(c.status().gnss).toMatchObject({ mayOwnIO: false, mayOwnRX: false, pps: { mode: 'off' } });
    expect(c.status().gnss?.ppsHistory?.samples.map(sample => sample.pulse)).toEqual([1, 2]);
    expect(p.guards).toEqual([]);
    await c.disconnect();
  });

  it('captures PPS through the standalone MIDI transport and keeps emergency cleanup available', async () => {
    const peer = new Peer();
    const devices = midiDevices(peer);
    const { client, midi } = controller(devices);
    await client.sources();
    await complete(connect(client, 1));
    await complete(client.command(2));
    await complete(applyPPS(client, 'input', { connector: 'ufl', polarity: 0 }));
    peer.ppsPulse = 3;
    await vi.advanceTimersByTimeAsync(800);
    expect(client.status().gnss?.ppsHistory?.samples).toEqual([{ pulse: 3, seconds: '103', nanoseconds: 42 }]);
    midi.close();
    await vi.advanceTimersByTimeAsync(40);
    expect(peer.armed).toBe(false);
    expect(peer.pps).toBe(0);

    const probe = new MidiPort(devices);
    await probe.port.call('sources');
    const { epoch } = await complete(probe.port.call<{ epoch: string }>('open', { id: 1 }));
    const outputFrame = { epoch, bytes: Array.from(ioCommand(7, 2, 5, mac, 6)) };
    await expect(probe.port.call('write', outputFrame)).rejects.toThrow('Invalid PPS command');
    const wrong = Uint8Array.of(0xcc, 0x47, 0x92, 0, 0x30, 0x76);
    const wrongDevice = { epoch, bytes: Array.from(ioCommand(7, 2, 5, wrong, 5)) };
    await expect(probe.port.call('write', wrongDevice)).rejects.toThrow('Invalid PPS command');
    await expect(probe.port.call('guard', { epoch, frames: [wrongDevice.bytes] })).rejects.toThrow('Invalid PPS command');
    probe.close();
  });

  it('configures and releases PPS output through the browser-enabled controller', async () => {
    const peer = new Peer();
    const { client, midi } = controller(midiDevices(peer), { allowPPSOutput: true });
    const ufl = { connector: 'ufl', polarity: 1 } as const;
    const gnss = { connector: 'gnss-header', polarity: 0 } as const;
    await client.sources();
    await complete(connect(client, 1));
    await expect(applyPPS(client, 'output', ufl)).rejects.toThrow('Start PTP');
    await complete(client.command(2));
    const output = await complete(applyPPS(client, 'output', ufl));
    expect(output).toMatchObject({
      mayOwnIO: true, pps: { mode: 'output', ...ufl },
    });
    expect(ppsEdgeLabel('output', output.pps!.polarity)).toBe('Rising edge on the second');
    expect(peer.pps).toBe(14);
    peer.ppsPulse = 3;
    await vi.advanceTimersByTimeAsync(1300);
    expect(peer.writes.some(wire => {
      const frame = decode(wire);
      return frame?.version === 6 && frame.raw[8] === 4;
    })).toBe(true);
    expect(client.status().gnss).toMatchObject({ pps: { mode: 'output', observedCaptures: 3, captureFresh: false } });
    expect(client.status().gnss!.statusAgeSeconds!).toBeLessThan(0.75);
    expect(client.status().gnss?.ppsHistory).toBeUndefined();
    expect(await complete(applyPPS(client, 'off', ufl))).toMatchObject({ mayOwnIO: false, pps: { mode: 'off' } });
    expect(peer.pps & 3).toBe(0);
    expect(peer.armed).toBe(true);
    const falling = await complete(applyPPS(client, 'output', gnss));
    expect(falling).toMatchObject({ pps: { mode: 'output', ...gnss } });
    expect(ppsEdgeLabel('output', falling.pps!.polarity)).toBe('Falling edge on the second');
    await complete(client.command(3));
    expect(client.status().gnss).toMatchObject({ mayOwnIO: false, pps: { mode: 'off' } });
    await client.disconnect();
    await client.sources();
    await complete(connect(client, 1));
    await complete(client.command(2));
    await complete(applyPPS(client, 'output', ufl));
    midi.close();
    await vi.advanceTimersByTimeAsync(40);
    expect(peer.armed).toBe(false);
    expect(peer.pps).toBe(0);
  });

  it('keeps input polarity and sends a canonical Off on either connector', () => {
    const input = (polarity: 0 | 1) => ppsValue({ operation: 'pps', mode: 'input', connector: 'ufl', polarity });
    expect([input(0), input(1)]).toEqual([5, 13]);
    for (const connector of ['ufl', 'gnss-header'] as const) {
      expect(ppsValue({ operation: 'pps', mode: 'off', connector, polarity: 1 })).toBe(0);
    }
  });

  it('defaults to the rising edge and matches choice labels to device readback', () => {
    expect(ppsEdgeChoices('input')).toEqual([
      { value: defaultPPSEdge, label: 'Rising edge' }, { value: '0', label: 'Falling edge' },
    ]);
    expect(ppsEdgeChoices('output')).toEqual([
      { value: defaultPPSEdge, label: 'Rising edge on the second' }, { value: '0', label: 'Falling edge on the second' },
    ]);
    for (const mode of ['input', 'output'] as const) {
      for (const { value, label } of ppsEdgeChoices(mode)) {
        expect(ppsEdgeLabel(mode, Number(value))).toBe(label);
      }
    }
  });

  it('renews PTM identification after Stop resets firmware ownership and bounds missing captures', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(1));
    expect(await complete(c.clockPTMSample(7))).toMatchObject({ captureWindowNs: 2000 });
    await complete(c.clockPTMSample(7)); expect(p.ioIdentifies).toBe(1);
    await complete(c.command(3)); expect(p.ioOwned).toBe(false);
    await complete(c.clockPTMSample(7)); expect(p.ioIdentifies).toBe(2);
    c.resetClockPTM(); await complete(c.clockPTMSample(7)); expect(p.ioIdentifies).toBe(3);
    p.dropCapture = true;
    await expect(complete(c.clockPTMSample(7), 350)).rejects.toThrow('within 300 ms');
    expect(c.status().commandBusy).toBe(false); await complete(c.command(1)); await c.disconnect();
  });
  it('reports explicit update denial, retains device binding and permits subsequent timing', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1);
    expect(await complete(c.firmwareInfo())).toEqual({ status: 'unavailable',
      reason: 'Persistent firmware updates are unavailable in this running image. Temporary timing firmware can still be used.' });
    expect(c.status().commandBusy).toBe(false);
    p.updaterMAC = Uint8Array.of(0xcc, 0x47, 0x92, 0, 0x0f, 0x37);
    expect(await complete(c.firmwareInfo())).toMatchObject({ status: 'unavailable', reason: expect.stringContaining('identity differs') });
    expect(c.status().commandBusy).toBe(false);
    await complete(c.command(2)); await complete(c.command(3)); await c.disconnect();
  });
  it('starts only after a fresh identity, reserves native Stop and confirms restored shutdown', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1);
    await complete(c.command(2)); expect(c.status().mayOwnActiveRun).toBe(true); expect(p.guards.length).toBe(1);
    const stop = decode(Uint8Array.from(p.guards[0]))!.raw; expect(stop[8]).toBe(3); expect(uint(stop, 4)).toBeGreaterThan(c.status().control!.sequence);
    await vi.advanceTimersByTimeAsync(3200); expect(p.writes.some(w => decode(w)!.raw[8] === 4)).toBe(true);
    await complete(c.command(3)); expect(c.status().mayOwnActiveRun).toBe(false); expect(p.guards).toEqual([]); await c.disconnect();
  });
  it('uses the sequence immediately following each clock snapshot for its correction', async () => {
    const peer = new Peer(); peer.caps = 31;
    const commands: { op: number; sequence: number; guard?: number }[] = [];
    const port = new NativePort(async (method, argument) => {
      if (method !== 'clockExchange') return peer.port.invoke(method, argument);
      const request = decode(Uint8Array.from(JSON.parse(argument).bytes))!.raw;
      const op = request[8], sequence = uint(request, 4);
      const guard = peer.guards[0] && uint(decode(Uint8Array.from(peer.guards[0]))!.raw, 4);
      commands.push({ op, sequence, guard });
      const reply = new Uint8Array(op === 8 ? 64 : 32);
      reply.set(request.slice(0, 9)); reply[10] = 2; reply[11] = 4; put(reply, 16, 7);
      reply.set(mac, 22); reply[28] = 42; reply[29] = op === 2 ? 31 : 127; reply[31] = 1;
      return JSON.stringify({ raw: Array.from(reply) });
    });
    const c = new TimeStickClient(port);
    await c.connect(1); await complete(c.command(1));
    await c.clockTransaction(async request => {
      await request(2); await request(8); await request(10, 0, 1, 7);
      await request(8); await request(9, 0, 0, 7);
    });
    for (const i of [2, 4]) {
      expect(commands[i].sequence).toBe(commands[i - 1].sequence + 1);
      expect(commands[i].guard).toBe(commands[i].sequence + 1);
    }
    await complete(c.command(3)); await c.disconnect();
  });
  it('stops after a lost Start acknowledgment without retrying Start', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1); p.dropOp = 2;
    await expect(complete(c.command(2), 1800)).rejects.toThrow('timed out'); expect(c.status().mayOwnActiveRun).toBe(false); expect(p.guards).toEqual([]);
    expect(p.writes.filter(w => decode(w)!.raw[8] === 2)).toHaveLength(1);
    expect(p.writes.filter(w => decode(w)!.raw[8] === 3)).toHaveLength(1); await c.disconnect();
  });
  it('ignores mismatched acknowledgments and does not start', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1); p.wrongIdentity = true;
    await expect(complete(c.command(2), 3200)).rejects.toThrow('timed out');
    expect(p.writes.map(w => decode(w)!.raw[8])).toEqual([1, 1]);
    expect(p.writes[0]).toEqual(p.writes[1]); await c.disconnect();
  });
  it('never counts heartbeat repetitions as extra timestamp exchanges', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1); const sample = row(true);
    p.queue.push(Array.from(sample), Array.from(sample)); await vi.advanceTimersByTimeAsync(80);
    const s = c.status(); expect(s.uniqueExchanges).toBe(1); expect(s.repeatedMeasurements).toBe(1); expect(s.exchanges![0].t1!.seconds).toBe('100');
    const report = JSON.parse(c.exportRun().json); expect(report.synchronizationLockVerified).toBe(false); await c.disconnect(); expect(p.saved).toBe(1);
  });
  it('negotiates legacy finite runs without inventing continuous support', async () => {
    const p = new Peer(); p.caps = 3; const c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(2));
    expect(c.status().continuousRun).toBe(false); const start = p.writes.map(w => decode(w)!.raw).find(b => b[8] === 2)!; expect(uint(start, 12)).toBe(60);
    await complete(c.command(3)); await c.disconnect();
  });
  it('denies persistent firmware mutation below the update UI', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1);
    for (let op = 16; op <= 24; op++) await expect(c.firmwareExchange(op, 1, 'a1b2c3d4-1111-4222-8333-123456789abc', '')).rejects.toThrow('qualified recovery');
    expect(p.writes).toHaveLength(0); await c.disconnect();
  });
  it('reports a link timeout and clears it after a new confirmed Start', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port);
    await c.connect(1); await complete(c.command(2));
    p.linkTimedOut = true;
    await vi.advanceTimersByTimeAsync(3400);
    expect(c.status()).toMatchObject({ mayOwnActiveRun: false, renewalError: expect.stringContaining('startup timed out') });
    expect(c.status().control?.nominalAndBuffersRestored).toBe(true);
    expect(c.status().controlEvents).toContainEqual(expect.objectContaining({ operation: 4, error: 2 }));
    p.linkTimedOut = false;
    p.queue.push([...row()]);
    await vi.advanceTimersByTimeAsync(60);
    await complete(c.command(2));
    expect(c.status().renewalError).toBeUndefined();
    await complete(c.command(3)); await c.disconnect();
  });

  it('stops after a renewal reports another generation', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(2)); p.generation = 8;
    await vi.advanceTimersByTimeAsync(3400); expect(c.status().renewalError).toContain('generation changed'); expect(p.armed).toBe(false); await c.disconnect();
  });
  it('reconnects for explicit cleanup without silently forgetting prior ownership', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port); await c.connect(1); await complete(c.command(2)); p.connected = false;
    await vi.advanceTimersByTimeAsync(80); expect(c.status().mayOwnActiveRun).toBe(true); await c.connect(1);
    expect(c.status().mayOwnActiveRun).toBe(true); await expect(c.command(2)).rejects.toThrow('Stop');
    await complete(c.command(3)); expect(c.status().mayOwnActiveRun).toBe(false); await c.disconnect();
  });
});
function image(p: Peer) {
  const payload = new Uint8Array(136).fill(1); payload.set([1, 2, 3, 4], 132); p.manifest.set(mac); put(p.manifest, 6, 132); put(p.manifest, 10, 4); put(p.manifest, 14, 4); p.manifest.set([1, 2, 3, 4], 18); p.manifest.set(createHash('sha256').update(payload).digest(), 22);
  return JSON.stringify({ format: 'timestick-pinned-ram-v1', manifestBase64: base64(p.manifest), payloadBase64: base64(payload) });
}
describe('portable RAM loading', () => {
  it('rejects a manifest/data version mismatch before opening USB', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port), parsed = JSON.parse(image(p));
    p.manifest[18] ^= 1; parsed.manifestBase64 = base64(p.manifest);
    await expect(c.ramLoad(1, JSON.stringify(parsed))).rejects.toThrow('verification failed');
    expect(p.connected).toBe(false); expect(p.writes).toHaveLength(0); expect(c.status().commandBusy).toBe(false);
  });
  it('preserves cancellation during package hashing and excludes another connection', async () => {
    const p = new Peer(), json = image(p); let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    const port = new NativePort(async (method, args) => { if (method === 'sha256') await gate; return p.port.invoke(method, args); });
    const c = new TimeStickClient(port), loading = c.ramLoad(1, json);
    const stopped = expect(loading).rejects.toThrow('cancelled');
    expect(c.status().commandBusy).toBe(true); await expect(c.connect(2)).rejects.toThrow('operation');
    c.ramCancel(); release(); await stopped;
    expect(p.connected).toBe(false); expect(p.writes).toHaveLength(0); expect(c.status().commandBusy).toBe(false);
  });
  it('preserves cancellation during device open and closes that late connection', async () => {
    const p = new Peer(), json = image(p); let release!: () => void, opening = false;
    const gate = new Promise<void>(resolve => { release = resolve; });
    const port = new NativePort(async (method, args) => { if (method === 'open') { opening = true; await gate; } return p.port.invoke(method, args); });
    const c = new TimeStickClient(port), loading = c.ramLoad(1, json);
    const stopped = expect(loading).rejects.toThrow('cancelled');
    await vi.advanceTimersByTimeAsync(0); expect(opening).toBe(true); c.ramCancel(); release(); await stopped;
    expect(p.connected).toBe(false); expect(p.writes).toHaveLength(0); expect(c.status().commandBusy).toBe(false);
  });
  it('releases the busy state and open device after UUID acquisition fails', async () => {
    const p = new Peer(), json = image(p); let deny = true;
    const port = new NativePort(async (method, args) => { if (method === 'uuid' && deny) throw new Error('UUID unavailable'); return p.port.invoke(method, args); });
    const c = new TimeStickClient(port);
    await expect(c.ramLoad(1, json)).rejects.toThrow('UUID unavailable');
    expect(p.connected).toBe(false); expect(c.status().commandBusy).toBe(false); expect(p.writes).toHaveLength(0);
    deny = false; await complete(c.ramLoad(1, json), 600); expect(p.connected).toBe(false);
  });
  it('rejects a regressing monotonic clock before sending a loader request', async () => {
    const p = new Peer(), json = image(p); let time = 100;
    const port = new NativePort(async (method, args) => { if (method === 'open') time = 99; return p.port.invoke(method, args); });
    const c = new TimeStickClient(port, () => time);
    await expect(c.ramLoad(1, json)).rejects.toThrow('expired'); expect(p.writes).toHaveLength(0); expect(p.connected).toBe(false);
  });
  it('checks a board-pinned manifest and distinguishes activation acknowledgment from boot verification', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port), json = image(p);
    const result = await complete(c.ramLoad(1, json), 600);
    expect(result).toMatchObject({ activationAcknowledged: true, bootVerified: false, bytes: 136, storage: 'ram' });
    expect(p.writes.filter(w => decode(w)!.raw[4] === 3)).toHaveLength(2); await c.disconnect();
  });
  it('sends no BEGIN when the device pins another image', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port), json = image(p); p.manifest[22] ^= 1;
    await expect(complete(c.ramLoad(1, json))).rejects.toThrow('does not admit'); expect(p.writes).toHaveLength(1); await c.disconnect();
  });
  it('never retries or cancels an activation whose acknowledgment was lost', async () => {
    const p = new Peer(), c = new TimeStickClient(p.port), json = image(p); p.dropActivation = true;
    await expect(complete(c.ramLoad(1, json), 2200)).rejects.toThrow('outcome is unconfirmed');
    expect(p.writes.filter(w => decode(w)!.raw[4] === 5)).toHaveLength(1); expect(p.writes.some(w => decode(w)!.raw[4] === 6)).toBe(false); await c.disconnect();
  });
});
function signedPeer() {
  const p = new Peer(), invoke = p.port.invoke, signature = new Uint8Array(Buffer.from(golden.signature, 'hex')), payload = new Uint8Array(Buffer.from(golden.payload, 'hex'));
  const manifest = new TextEncoder().encode(golden.manifest), bytes = new Uint8Array(16 + manifest.length + 384 + payload.length);
  bytes.set(new TextEncoder().encode('TSTKRM01')); put(bytes, 8, manifest.length); put(bytes, 12, 384, 2);
  bytes.set(manifest, 16); bytes.set(signature, 16 + manifest.length); bytes.set(payload, 16 + manifest.length + 384);
  const text = JSON.stringify({ format: 'timestick-signed-ram-v1', packageBase64: base64(bytes) });
  const key = createPublicKey({ key: Buffer.from(golden.publicDER, 'hex'), type: 'spki', format: 'der' });
  const trust = ramFirmwareTrust(async b => new Uint8Array(createHash('sha256').update(b).digest()), new Map([['test-key', {
    algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384,
    verify: async (message, proof) => verify('sha256', message, { key, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }, proof),
  }]]));
  let dropHandoff = false, rejectAuth = false, cancel: (() => void) | undefined, cancelHandoff: (() => void) | undefined;
  const replies = golden.frames.map(frame => decodeRAMAuth(sysex(6, 0x41, new Uint8Array(Buffer.from(frame.response, 'hex'))))!);
  p.manifest = replies.find(reply => reply.operation === 0x12)!.body.slice(12);
  p.port = new NativePort(async (method, args) => {
    const result = await invoke(method, args);
    if (method === 'write') {
      const q = decodeRAMAuth(Uint8Array.from(JSON.parse(args).bytes), false);
      if (q) {
        let b: Uint8Array;
        if (q.operation === 1) { b = replies[0].body.slice(); b[4] = 0; put(b, 8, 10000); }
        else if (q.operation === 0x14) { b = new Uint8Array(12); b[2] = 5; }
        else b = replies[q.request - 2].body.slice();
        if (q.operation === 0x11) cancel?.();
        if (q.operation === 0x13) cancelHandoff?.();
        if (q.operation === 0x12 && rejectAuth) put(b, 0, 4, 2);
        if (!(q.operation === 0x13 && dropHandoff)) p.queue.push(Array.from(ramAuthPacket(q.operation, q.request, q.owner, b, true)));
      }
    }
    return result;
  });
  return { p, text, trust, dropHandoff: () => { dropHandoff = true; }, rejectAuth: () => { rejectAuth = true; }, cancelOnChunk: (f: () => void) => { cancel = f; }, cancelOnHandoff: (f: () => void) => { cancelHandoff = f; } };
}
describe('integrated portable signed RAM loader', () => {
  it('queries bootstrap identity without claiming or transferring', async () => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port);
    expect(await complete(c.ramInfo(1), 1000)).toMatchObject({ model: 'TimeStick3', mac: 'cc:47:92:00:30:75', serial: '00003075', signedRAMSupported: true });
    expect(b.p.writes.map(w => decodeRAMAuth(w, false)!.operation)).toEqual([1]); expect(b.p.connected).toBe(false);
  });
  it.each([{ mac: 'cc:47:92:00:0d:d8', serial: '00003075' }, { mac: 'cc:47:92:00:30:75', serial: 'OTHER' }])('rejects a different selected identity before CLAIM: %j', async target => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port, undefined, { trust: b.trust, appVersion: '1.1.1' });
    const mismatchMAC = target.mac !== 'cc:47:92:00:30:75';
    await expect(complete(c.ramLoad(1, b.text, target), 1000)).rejects.toThrow(mismatchMAC ? 'selected device' : 'not admitted');
    expect(b.p.writes.map(w => decodeRAMAuth(w, false)!.operation)).toEqual(mismatchMAC ? [] : [1]); expect(b.p.connected).toBe(false);
  });
  it('passes a matching selected identity through auth without modifying the signed package', async () => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port, undefined, { trust: b.trust, appVersion: '1.1.1' });
    expect(await complete(c.ramLoad(1, b.text, { mac: 'cc:47:92:00:30:75', serial: '00003075' }), 1500)).toMatchObject({ activationAcknowledged: true, bootVerified: false });
  });
  it('fails closed before changing an existing connection when no RAM key is admitted', async () => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port); await c.connect(1);
    await expect(c.ramInspect(b.text)).rejects.toThrow('not trusted'); await expect(c.ramLoad(1, b.text)).rejects.toThrow('not trusted');
    expect(c.status().connected).toBe(true); expect(b.p.writes).toHaveLength(0); await c.disconnect();
  });
  it('passes the authenticated owner and sequence into TVR1 and closes after activation', async () => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port, undefined, { trust: b.trust, appVersion: '1.1.1' });
    expect(await c.ramInspect(b.text)).toMatchObject({ storage: 'ram', bytes: 136, packageKind: 'signed', mac: '' });
    expect(await complete(c.ramLoad(1, b.text), 1500)).toMatchObject({ storage: 'ram', activationAcknowledged: true, bootVerified: false, mac: 'cc:47:92:00:30:75' });
    const packets = b.p.writes.map(w => decode(w)!), auth = packets.filter(p => p.version === 6), transfer = packets.filter(p => p.version === 5);
    expect(auth.at(-1)!.raw[4]).toBe(0x13); expect(uint(transfer[0].raw, 8)).toBe(uint(auth.at(-1)!.raw, 8) + 1);
    expect(transfer.every(p => Array.from(p.raw.slice(12, 28)).join() === Array.from(auth[0].raw.slice(12, 28)).join())).toBe(true);
    expect(c.status().connected).toBe(false); expect(c.status().commandBusy).toBe(false);
  });
  it('rejects an old app before opening USB and preserves cancellation during signature verification', async () => {
    const b = signedPeer(); const old = new TimeStickClient(b.p.port, undefined, { trust: b.trust, appVersion: '1.0.0' });
    await expect(old.ramLoad(1, b.text)).rejects.toThrow('Update Time Card Studio'); expect(b.p.connected).toBe(false);
    let release!: () => void; const wait = new Promise<void>(resolve => { release = resolve; }); const original = b.trust.keys.get('test-key')!;
    const c = new TimeStickClient(b.p.port, undefined, { trust: { ...b.trust, keys: new Map([['test-key', { ...original, verify: async (message, proof) => { await wait; return original.verify(message, proof); } }]]) }, appVersion: '1.1.1' });
    const pending = c.ramLoad(1, b.text), stopped = expect(pending).rejects.toThrow('cancelled'); c.ramCancel(); release(); await stopped;
    expect(b.p.connected).toBe(false); expect(b.p.writes).toHaveLength(0);
  });
  it.each(['cancel', 'reject', 'handoff-timeout'])('does not transfer payload after %s', async mode => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port, undefined, { trust: b.trust, appVersion: '1.1.1' });
    if (mode === 'cancel') b.cancelOnChunk(() => c.ramCancel());
    if (mode === 'reject') b.rejectAuth();
    if (mode === 'handoff-timeout') b.dropHandoff();
    await expect(complete(c.ramLoad(1, b.text), 1800)).rejects.toThrow(mode === 'cancel' ? 'cancelled' : mode === 'reject' ? 'refused' : 'unconfirmed');
    expect(b.p.writes.some(w => decode(w)!.version === 5)).toBe(false);
    const last = decodeRAMAuth(b.p.writes.at(-1)!, false)!; expect(last.operation).toBe(mode === 'handoff-timeout' ? 0x13 : 0x14);
    expect(c.ramStatus().phase).toBe(mode === 'handoff-timeout' ? 'handoff-unconfirmed' : 'cancelled'); expect(b.p.connected).toBe(false);
  });
  it('cancels TVR1 ownership if cancellation arrives in the HANDOFF acknowledgement', async () => {
    const b = signedPeer(), c = new TimeStickClient(b.p.port, undefined, { trust: b.trust, appVersion: '1.1.1' });
    b.cancelOnHandoff(() => c.ramCancel()); await expect(complete(c.ramLoad(1, b.text), 1500)).rejects.toThrow('cancelled');
    const transfer = b.p.writes.map(w => decode(w)!).filter(w => w.version === 5);
    expect(transfer.map(w => w.raw[4])).toEqual([6]); expect(c.ramStatus().phase).toBe('cancelled'); expect(b.p.connected).toBe(false);
  });
});
describe('wire compatibility and bounds', () => {
  it('recovers framing after corruption and handles split/interleaved realtime bytes', () => {
    const f = new MIDIFramer(), b = row(true); expect(f.feed(b.slice(0, 30))).toEqual([]); const rest = Uint8Array.from([0xf8, ...b.slice(30)]); expect(f.feed(rest)).toEqual([b]);
    f.feed(Uint8Array.from([0xf0, ...Array(900).fill(0)])); expect(f.feed(b)).toEqual([b]); const broken = b.slice(); broken[20] ^= 1; expect(telemetry(broken)).toBeNull();
  });
  it('distinguishes RAM transfers from persistent update requests and rejects wrong owners', () => {
    const owner = 'a1b2c3d4-1111-4222-8333-123456789abc'; const request = updatePacket(true, 1, 1, owner, new Uint8Array());
    expect(decode(request)!.raw.slice(0, 4)).toEqual(Uint8Array.of(84, 86, 82, 49)); expect(updateReply(request, true, 1, 1, owner)).toBeNull();
    expect(() => updatePacket(true, 1, 0, owner, new Uint8Array())).toThrow();
    expect(() => gnssCommand(1, 1, 1, mac, 9600)).toThrow(); expect(() => gnssCommand(1, 1, 2, mac, 115200)).not.toThrow();
  });
});
