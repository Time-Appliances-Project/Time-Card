import { afterEach, describe, expect, it } from 'vitest';
import { spawn } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fixture, publicModulusHex, hash, trust, transferId } from './firmware-fixture';
import { firmwareBase64 } from '../../src/features/timestick/firmware-catalog';
import { validateFirmwarePackage } from '../../src/features/timestick/firmware-package';
import { deviceInfo } from '../../../../packages/timestick-client/update-wire';
import { firmwareWireTransport } from '../../src/features/timestick/firmware-wire';
import { FirmwareInstaller, parseFirmwareInstallRecord, type FirmwareInstallRecord } from '../../src/features/timestick/firmware-install';

const peerPath = process.env.TIMESTICK_UPDATER_PEER;
const cleanup: (() => void)[] = [];
afterEach(() => { while (cleanup.length) cleanup.pop()!(); });
function image(seed: number) {
  const b = new Uint8Array(98304).fill(255), code = Uint8Array.from({ length: 256 + seed * 4 }, (_, i) => (i * 13 + seed) & 255);
  const data = Uint8Array.from({ length: 64 + seed * 4 }, (_, i) => (i * 7 + seed) & 255);
  const crc = (p: Uint8Array) => { let v = 0; for (const x of p) { v ^= x << 8; for (let i = 0; i < 8; i++) v = ((v << 1) ^ (v & 0x8000 ? 0x1021 : 0)) & 65535; } return v; };
  b.fill(0, 0, 256); b.set(new TextEncoder().encode('TSTKAPP2'));
  data.set([1, 2, 113, 164]); b.set(data.subarray(0, 4), 28);
  const v = new DataView(b.buffer); v.setUint32(8, code.length, true); v.setUint32(12, data.length, true);
  v.setUint16(16, crc(code), true); v.setUint16(18, crc(data), true); v.setUint32(20, 2, true); v.setUint32(24, 0x3400, true);
  b.set(code, 256); b.set(data, 0x14000); return b;
}
async function bench() {
  const fixtures = [1, 2].map(n => fixture({ keyId: 'offline-test', hardwareRevision: 'V3', imageABI: 'tstk-rv32-app-v2',
    imageVersion: `1.0.${n}`, releaseCounter: n, packageId: `09d61dca-9621-4e8b-9810-${n.toString().padStart(12, '0')}` }, image(n)));
  const selectedTrust = { ...trust, keys: new Map([['offline-test', trust.keys.get('test-release')!]]) };
  const pkg = await validateFirmwarePackage(fixtures[1].bytes, selectedTrust);
  const folder = mkdtempSync(join(tmpdir(), 'timestick-updater-review-')), config = join(folder, 'config.json');
  writeFileSync(config, JSON.stringify({ modulus: publicModulusHex, packages: Object.fromEntries(fixtures.map((f, i) => [String(i + 1), {
    payload: firmwareBase64(f.payload), manifest: firmwareBase64(new TextEncoder().encode(f.manifestJSON)), signature: firmwareBase64(f.signature),
  }])) }));
  const process = spawn('/usr/bin/python3', [peerPath!, config]);
  const lines = createInterface({ input: process.stdout });
  type Reply = { body: string; error?: string; writes: number };
  const pending: { resolve: (v: Reply) => void; reject: (e: Error) => void }[] = [];
  let stderr = ''; process.stderr.on('data', data => { stderr += data; });
  lines.on('line', line => { const item = pending.shift()!, value = JSON.parse(line) as Reply; value.error ? item.reject(new Error(value.error)) : item.resolve(value); });
  process.on('exit', () => { for (const p of pending.splice(0)) p.reject(new Error(`C peer exited: ${stderr}`)); });
  cleanup.push(() => { process.stdin.end(); process.kill(); lines.close(); rmSync(folder, { recursive: true, force: true }); });
  const rpc = (value: object) => new Promise<Reply>((resolve, reject) => { pending.push({ resolve, reject }); process.stdin.write(`${JSON.stringify(value)}\n`); });
  let saved: FirmwareInstallRecord | undefined, active = true, failSave = false, withdrawn = false, lostOp = 0, wrongDevice = false;
  const ops: number[] = [], queries: string[] = [];
  const query = async () => {
    const r = await rpc({ op: 1, request: 1, transfer: transferId, body: '' });
    const parsed = deviceInfo(Buffer.from(r.body, 'base64'), 1000);
    return { ...parsed, serial: wrongDevice ? 'OTHER' : parsed.serial };
  };
  const first = await query(), policy = { appVersion: '1.1.1', channel: 'stable' as const, qualifiedRecoveryImages: new Set([first.recoveryImageSHA256]) };
  const port = firmwareWireTransport(async (op, request, transfer, body) => {
    ops.push(op); const r = await rpc({ op, request, transfer, body });
    if (lostOp === op) { lostOp = 0; throw new Error('Lost USB acknowledgment'); }
    return r.body;
  }, first);
  const create = (restore = false, overridePolicy = policy) => new FirmwareInstaller(pkg, first, hash(fixtures[1].bytes), transferId, {
    query, port, policy: overridePolicy, now: () => 1000, active: () => active, progress: () => undefined,
    save: async record => { if (failSave) throw new Error('Storage full'); saved = parseFirmwareInstallRecord(JSON.stringify(record)); },
    recheckPublication: async d => { queries.push(d.bootState); if (withdrawn) throw new Error('Release withdrawn'); },
  }, restore ? saved : undefined);
  return { create, query, ops, queries, enterNext: () => port.enterRecovery(1, '30933b41-e770-4ccf-94bd-3b17659b155f'), saved: () => saved, boot: async (boot: 'rescue' | 'trial') => { await rpc({ boot }); },
    failSave: () => { failSave = true; }, pause: () => { active = false; }, withdraw: () => { withdrawn = true; },
    lose: (op: number) => { lostOp = op; }, wrong: () => { wrongDevice = true; }, policy };
}

describe('persistent update record', () => {
  it('rejects corrupt records and unsupported sizes before USB is opened', () => {
    expect(() => parseFirmwareInstallRecord('{}')).toThrow();
    expect(() => parseFirmwareInstallRecord('x'.repeat(8193))).toThrow();
  });
});

describe.skipIf(!peerPath)('app installer against actual C firmware with in-memory flash', () => {
  it('updates all 384 pages, reboots, confirms the running image and preserves the old slot', async () => {
    const b = await bench(); expect(await b.create().start()).toBe('reconnect-recovery');
    await b.boot('rescue'); expect(await b.create(true).continue()).toBe('reconnect-trial');
    expect(b.ops.filter(op => op === 0x13)).toHaveLength(384);
    await b.boot('trial'); expect(await b.create(true).continue()).toBe('complete');
    expect((await b.query()).bootState).toBe('confirmed'); expect(b.saved()?.stage).toBe('complete');
    expect(b.queries).toContain('trial');
    expect(await b.query()).toMatchObject({ recoveryEntry: true, inactiveSlotStaging: false, confirmedReleaseCounter: 2 });
    expect((await b.enterNext()).phase).toBe('rebooting');
    await b.boot('rescue');
    expect(await b.query()).toMatchObject({ bootState: 'rescue', confirmedReleaseCounter: 2, inactiveSlotStaging: true });
  }, 30000);
  it('reconciles a lost write reply without resending that page', async () => {
    const b = await bench(); await b.create().start(); await b.boot('rescue'); b.lose(0x13);
    await expect(b.create(true).continue()).rejects.toThrow(/Lost/);
    expect(b.saved()?.checkpoint.highestSubmittedBytes).toBe(256);
    expect(await b.create(true).continue()).toBe('reconnect-trial');
    expect(b.ops.filter(op => op === 0x13)).toHaveLength(384);
  }, 30000);
  it('never repeats an ambiguous activation or confirmation', async () => {
    const b = await bench(); await b.create().start(); await b.boot('rescue'); b.lose(0x15);
    await expect(b.create(true).continue()).rejects.toThrow(/Lost/);
    expect(await b.create(true).continue()).toBe('reconnect-trial');
    expect(b.ops.filter(op => op === 0x15)).toHaveLength(1);
    await b.boot('trial'); b.lose(0x16);
    await expect(b.create(true).continue()).rejects.toThrow(/Lost/);
    expect(await b.create(true).continue()).toBe('complete');
    expect(b.ops.filter(op => op === 0x16)).toHaveLength(1);
  }, 30000);
  it('persists intent before a reset and refuses to repeat an unconfirmed recovery entry', async () => {
    const b = await bench(); b.lose(0x18);
    await expect(b.create().start()).rejects.toThrow(/Lost/);
    expect(b.saved()?.stage).toBe('recovery-requested');
    await expect(b.create(true).continue()).rejects.toThrow(/recovery/);
    expect(b.ops.filter(op => op === 0x18)).toHaveLength(1);
  });
  it('sends no mutating command without storage, qualification, publication and foreground preflight', async () => {
    const b = await bench();
    expect(() => b.create(false, { ...b.policy, qualifiedRecoveryImages: new Set() })).toThrow(/qualified/);
    b.failSave(); await expect(b.create().start()).rejects.toThrow(/Storage/); expect(b.ops).toEqual([]);
    const c = await bench(); c.withdraw(); await expect(c.create().start()).rejects.toThrow(/withdrawn/); expect(c.ops).toEqual([]);
    const d = await bench(); d.pause(); await expect(d.create().start()).rejects.toThrow(/paused/); expect(d.ops).toEqual([]);
  });
  it('rejects another physical device after reboot before uploading authorization', async () => {
    const b = await bench(); await b.create().start(); await b.boot('rescue'); b.wrong();
    await expect(b.create(true).continue()).rejects.toThrow(/same device/);
    expect(b.ops).toEqual([0x18]);
  });
});
