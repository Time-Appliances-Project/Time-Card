import { describe,it,expect,vi,beforeEach,afterEach } from 'vitest';
import { captureReadinessError, correlateWindowsPTM } from '../../../../packages/timestick-client/host-ptm';
import type {ClockSample} from '../../../../packages/timestick-client/clock-fit';
describe('Windows hardware USB reference',()=>{
  const f={frame:16383,reference:'1000000000',observed:'1001000000',uncertainty:125000,generation:1};
  const d={status:0,flags:15,generation:3,sequence:1,arrivalMilliseconds:0,captureWindowNs:200,deviceMidpointNs:'1712345678987654321',usbCounter:60};
  it('distinguishes a missing capture from an independently measured link failure',()=>{
    expect(captureReadinessError(true).message).toContain('USB link calibrated');
    expect(captureReadinessError(false).message).toContain('Waiting for USB link-delay calibration');
    expect(captureReadinessError().message).toContain('calibration is unknown');
  });
  it('resolves frame roll-over and the 60 MHz fraction without losing PHC precision',()=>{
    const s=correlateWindowsPTM(f,d,999900000n,{} as ClockSample);
    expect(s.midpoint).toBe(1000126000n);expect(s.device).toBe(1712345678987654321n);
    expect(s.uncertainty).toBeGreaterThanOrEqual(125100);
  });
  it('rejects a different microframe epoch and an uncalibrated device',()=>{
    expect(()=>correlateWindowsPTM(f,{...d,usbCounter:400*8192},999900000n,{} as ClockSample)).toThrow(/same capture/);
    expect(()=>correlateWindowsPTM(f,{...d,status:1,flags:3},999900000n,{} as ClockSample)).toThrow(/calibration is unknown/);
  });
});

// Link measurement can succeed while the stick's hardware clock is idle.
it('keeps a calibrated link visible when the clock is not ready', async () => {
  const { AndroidClockSession } = await import('../../src/features/timestick/android-clock-session');
  const raw = Array(64).fill(0); raw[8] = 8; raw[9] = 3; raw[16] = 12;
  let finished!: () => void;
  const done = new Promise<void>(resolve => { finished = resolve; });
  const client = {
    now: () => 500, status: () => ({ connected: true }), resetClockPTM() {},
    clockTransaction: (fn: (r: () => Promise<unknown>) => unknown) => fn(async () => ({
      raw, sent: '1', received: '2', wallHost: '1', wallNs: '1',
    })),
    windowsLinkOnClockLane: async (run: number) => {
      expect(run).toBe(12); return { linkDelayValid: true, generation: 7 };
    },
    stopHostPTM: async () => { finished(); },
  };
  const port = { call: async (method: string) => method === 'clockNow' ? { now: '3' } : { active: false } };
  const bridge = new AndroidClockSession(client as unknown as import('../../../../packages/timestick-client/client').TimeStickClient,
    port as unknown as import('../../../../packages/timestick-client/port').NativePort, 'windows');
  await bridge.start('fromStick'); await done;
  const state = await bridge.status();
  expect(state.ptm).toMatchObject({ clockReady: false, calibrated: true, usedForClockFit: false });
  expect(state.locked).toBe(false);
  await bridge.stop();
});

it('does not arm the hardware clock while Windows is opening its tracker', async () => {
  const { AndroidClockSession } = await import('../../src/features/timestick/android-clock-session');
  let release!: () => void, entered!: () => void;
  const waiting = new Promise<void>(r => { release = r; });
  const opened = new Promise<void>(r => { entered = r; });
  const operations: number[] = [];
  const client = {
    status: () => ({ connected: true }), resetClockPTM() {}, stopHostPTM: async () => {},
    command: async () => {}, prepareHostPTM: async () => { entered(); await waiting; },
    clockTransaction: (fn: (r: (op: number) => Promise<unknown>) => unknown) => fn(async op => {
      operations.push(op); throw Error('No hardware in unit test');
    }),
  };
  const port = { call: async (m: string) => m === 'clockNow' ? { now: '3' } : { active: false } };
  const bridge = new AndroidClockSession(client as unknown as import('../../../../packages/timestick-client/client').TimeStickClient,
    port as unknown as import('../../../../packages/timestick-client/port').NativePort, 'windows');
  await bridge.start('toStick'); await opened;
  expect(operations).toEqual([]);
  const stopped = bridge.stop(); release(); await stopped;
  expect(operations).toEqual([]);
});

describe('Windows first host clock stop', () => {
  async function fixture(mode: 'windows' | 'linux' = 'windows', fault = '') {
    const { AndroidClockSession } = await import('../../src/features/timestick/android-clock-session');
    let starts = 0, stops = 0, armed = false, initialized = false, sessionID = 'a';
    const origin = Date.now();
    const now = () => BigInt(Date.now() - origin + 1) * 1000000n;
    let sequence = 0;
    const status = () => ({ generation: starts, phase: armed ? 2 : 9, armed, error: 0, nominalAndBuffersRestored: !armed });
    const client = {
      now: () => Date.now(), status: () => ({ connected: true, sessionID, control: status() }),
      resetClockPTM() {}, async stopHostPTM() {}, async prepareHostPTM() {},
      async command(op: number) {
        if (op === 3) { ++stops; armed = false; }
        return { ...status(), ...(fault === 'cleanup' && stops ? { nominalAndBuffersRestored: false } : {}) };
      },
      windowsPTMOnClockLane: async () => {
        const host = now() - 1000n;
        return {
          start: host - 1000n,
          frame: { frame: 22, observed: String(now()), reference: String(host), uncertainty: 125000, generation: 1 },
          capture: { status: 0, sequence: ++sequence, flags: 15, generation: 7, arrivalMilliseconds: Date.now(),
            captureWindowNs: 200, deviceMidpointNs: String(host), usbCounter: 22 * 8192 },
        };
      },
      windowsLinkOnClockLane: async () => ({
        linkDelayValid: fault !== 'link', generation: 7, usbActive: true, enabled: true, autoUpdate: true,
      }),
      clockTransaction: (fn: (request: (op: number) => Promise<unknown>) => unknown) => fn(async op => {
        if (op === 2) { starts++; initialized = false; armed = true; }
        if (op === 10) initialized = true;
        if (op === 8 && initialized && (starts === 1 || fault !== 'recover')) armed = false;
        const raw = Array(64).fill(0);
        raw[8] = op; raw[9] = armed ? 0 : 3; raw[10] = armed ? 2 : 9;
        raw[16] = starts; raw[29] = 127; raw[30] = armed ? 0 : 1;
        raw[31] = armed ? 1 : 0; raw[60] = armed ? 3 : 0;
        if (!armed && starts && fault === 'run') raw[16]++;
        if (!armed && starts && fault === 'error') raw[12] = 60;
        raw[59] = 128;
        return { raw, sent: String(now()-2000n), received: String(now()), wallHost: String(now()), wallNs: String(now()) };
      }),
    };
    const port = { call: async (m: string) => m === 'clockNow' ? { now: String(now()) } : { active: false } };
    const bridge = new AndroidClockSession(client as unknown as import('../../../../packages/timestick-client/client').TimeStickClient,
      port as unknown as import('../../../../packages/timestick-client/port').NativePort, mode);
    await bridge.start('toStick');
    return { bridge, counts: () => [starts, stops], replace: () => { sessionID = 'b'; } };
  }
  beforeEach(() => { vi.useFakeTimers(); });
  afterEach(() => { vi.useRealTimers(); });
  it('fits fresh correlated pairs on the second run from one Start', async () => {
    const f = await fixture('windows', 'recover');
    await vi.advanceTimersByTimeAsync(1800);
    expect(f.counts()).toEqual([2, 1]);
    expect(await f.bridge.status()).toMatchObject({ locked: true, clockTransport: 'usbPTM',
      ptm: { clockReady: true, valid: true, calibrated: true, hostCorrelated: true, sequence: 5 } });
    const done = f.bridge.stop();
    await vi.advanceTimersByTimeAsync(220);
    await done;
    expect(f.counts()).toEqual([2, 2]);
  });
  it('allows one reacquisition only and does not carry samples into the retry', async () => {
    const f = await fixture();
    await vi.advanceTimersByTimeAsync(201);
    expect(f.counts()).toEqual([1, 1]);
    await vi.advanceTimersByTimeAsync(750);
    expect(f.counts()).toEqual([2, 2]);
    expect(await f.bridge.status()).toMatchObject({ state: 'failed', locked: false, samples: 0 });
  });
  it.each(['run', 'error', 'cleanup', 'link', 'linux', 'reconnect', 'cancel'])('blocks recovery on %s', async fault => {
    const f = await fixture(fault === 'linux' ? 'linux' : 'windows', fault);
    await vi.advanceTimersByTimeAsync(201);
    if (fault === 'reconnect') f.replace();
    const done = fault === 'cancel' ? f.bridge.stop() : undefined;
    await vi.advanceTimersByTimeAsync(900);
    await done;
    expect(f.counts()).toEqual([1, 1]);
    expect((await f.bridge.status()).locked).toBe(false);
  });
});
