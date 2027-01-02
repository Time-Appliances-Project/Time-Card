import { describe, expect, it } from 'vitest';
import { validateSignedRAMPackage, signedRAMContents } from '../../../../packages/timestick-firmware/ram-package';
import { decodeRAMAuth, ramAuthDevice, ramAuthPacket, RAMAuthorizationSession, RAMAuthTimeout, signedRAMTransferManifest } from '../../../../packages/timestick-client/ram-auth';
import { crc32, decode, hex, put, sysex, uint } from '../../../../packages/timestick-client/wire';
import { ramOwner, ramTestTrust, signedRAMFixture } from './signed-ram-fixture';

type Request = NonNullable<ReturnType<typeof decodeRAMAuth>>;
async function bench() {
  const f = signedRAMFixture(), pkg = await validateSignedRAMPackage(f.bytes, ramTestTrust), contents = signedRAMContents(pkg);
  const requests: Request[] = [], wires: Uint8Array[] = []; let cancelled = false, clock = 1000, received = 0;
  let intercept: ((q: Request, body: Uint8Array, wire: Uint8Array) => Uint8Array | Promise<Uint8Array>) | undefined;
  const info = (phase: number) => {
    const b = new Uint8Array(128); put(b, 2, 1, 2); b[4] = phase; b[5] = 1; put(b, 6, 128, 2); put(b, 8, phase ? 60000 : 8000);
    put(b, 12, 1); put(b, 16, 2, 2); put(b, 18, 1, 2); put(b, 20, 2048, 2); put(b, 22, 384, 2);
    put(b, 24, 0x11000); put(b, 28, 0x1000); put(b, 32, 0x3400); b.set([2, 0, 0, 0, 0, 1], 36);
    b.set(new TextEncoder().encode('TEST0001'), 42); b.set(new TextEncoder().encode(f.manifest.hardwareRevision), 74); b.set(new TextEncoder().encode(f.manifest.imageABI), 90); return b;
  };
  const exchange = async (wire: Uint8Array) => {
    const q = decodeRAMAuth(wire, false)!; expect(q).not.toBeNull(); requests.push(q); wires.push(wire.slice());
    let b: Uint8Array;
    if (q.operation <= 2) b = info(q.operation === 1 ? 0 : 1);
    else {
      if (q.operation === 0x10 || q.operation === 0x14) received = 0;
      if (q.operation === 0x11) received = uint(q.body, 0, 2) + q.body.length - 2;
      b = new Uint8Array(q.operation === 0x12 ? 66 : 12);
      b[2] = q.operation === 0x12 ? 3 : q.operation === 0x13 ? 4 : q.operation === 0x14 ? 5 : 2;
      put(b, 4, received, 2); put(b, 8, q.operation === 0x14 ? 0 : 59000);
      if (q.operation === 0x12) b.set(signedRAMTransferManifest(f.manifest, '02:00:00:00:00:01'), 12);
    }
    return intercept ? intercept(q, b, wire) : ramAuthPacket(q.operation, q.request, q.owner, b, true);
  };
  const make = () => new RAMAuthorizationSession({ owner: ramOwner, exchange, cancelled: () => cancelled, now: () => clock });
  return { f, pkg, contents, requests, wires, make, intercept: (fn: typeof intercept) => { intercept = fn; }, cancel: () => { cancelled = true; }, time: (n: number) => { clock = n; } };
}
const response = (q: Request, b: Uint8Array) => ramAuthPacket(q.operation, q.request, q.owner, b, true);

describe('resident signed RAM authorization', () => {
  it('claims the package hash, authenticates exact bytes and hands off the same owner and request floor', async () => {
    const b = await bench(), result = await b.make().authorize(b.pkg, '1.1.1', { mac: '02:00:00:00:00:01', serial: 'TEST0001' });
    const claim = b.requests[1]; expect(hex(claim.body.slice(0, 16))).toBe(b.f.manifest.packageId.replaceAll('-', ''));
    expect(claim.body.slice(16)).toEqual(b.contents.manifestHash);
    expect(Array.from(b.requests.filter(q => q.operation === 0x11).flatMap(q => Array.from(q.body.slice(2))))).toEqual([...b.contents.manifestBytes, ...b.contents.signature]);
    expect(result.owner).toBe(ramOwner); expect(result.lastRequestID).toBe(b.requests.length); expect(result.bootVerified).toBe(false);
    expect(result.transferManifest).toEqual(signedRAMTransferManifest(b.pkg.manifest, '02:00:00:00:00:01'));
    expect(b.requests.map(q => q.request)).toEqual(b.requests.map((_, i) => i + 1));
  });
  it('rejects unknown trust tokens, old app versions and preflight cancellation before USB', async () => {
    const b = await bench();
    await expect(b.make().authorize({ ...b.pkg }, '1.1.1')).rejects.toThrow('Cryptographically');
    await expect(b.make().authorize(b.pkg, '1.0.0')).rejects.toThrow('Update Time Card Studio');
    b.cancel(); await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('cancelled'); expect(b.requests).toHaveLength(0);
  });
  it('does not claim an unsupported, mismatched or already-owned device', async () => {
    for (const change of [(b: Uint8Array) => { b[5] = 0; }, (b: Uint8Array) => { b[74] = 88; }, (b: Uint8Array) => { b[4] = 1; }, (b: Uint8Array) => { put(b, 12, 10); }, (b: Uint8Array) => { put(b, 12, 0); }]) {
      const b = await bench(); b.intercept((q, r) => { change(r); return response(q, r); });
      await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow(); expect(b.requests.map(q => q.operation)).toEqual([1]);
    }
  });
  it('permits a zero release floor only when signed RAM admission is disabled', async () => {
    const b = await bench();
    b.intercept((q, r) => {
      r[5] = 0; put(r, 12, 0);
      expect(ramAuthDevice(r)).toMatchObject({ signedRAMSupported: false, minimumReleaseCounter: 0 });
      r[5] = 1; expect(() => ramAuthDevice(r)).toThrow('capabilities');
      r[5] = 0; return response(q, r);
    });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow(); expect(b.requests).toHaveLength(1);
  });
  it('cancels its own claim when the board changes between query and claim', async () => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 2) r[42] = 88; return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('changed'); expect(b.requests.map(q => q.operation)).toEqual([1, 2, 0x14]);
  });
  it.each([2, 0x11])('retries only an exact timed-out claim or chunk (%d)', async op => {
    const b = await bench(); let dropped = false;
    b.intercept((q, r) => { if (q.operation === op && !dropped) { dropped = true; throw new RAMAuthTimeout('Lost acknowledgement'); } return response(q, r); });
    await b.make().authorize(b.pkg, '1.1.1');
    const at = b.requests.findIndex(q => q.operation === op); expect(b.wires[at + 1]).toEqual(b.wires[at]);
  });
  it('does not retry a malformed chunk acknowledgement and cancels the claim', async () => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x11) r[4] ^= 1; return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('acknowledgement');
    expect(b.requests.filter(q => q.operation === 0x11)).toHaveLength(1); expect(b.requests.at(-1)?.operation).toBe(0x14);
  });
  it('stops and cancels when cancellation arrives during an in-flight chunk', async () => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x11) b.cancel(); return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('cancelled');
    expect(b.requests.at(-1)?.operation).toBe(0x14); expect(b.requests.some(q => q.operation === 0x12)).toBe(false);
  });
  it.each([4, 9])('stops on device refusal %d, without fallback claims for resetRequired', async status => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x12) put(r, 0, status, 2); return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow(status === 9 ? 'power reset' : 'refused');
    expect(b.requests.some(q => q.operation === 0x13)).toBe(false); expect(b.requests.some(q => q.operation === 0x14)).toBe(status !== 9);
  });
  it('never hands off a different derived payload manifest', async () => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x12) r[65] ^= 1; return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('different RAM image'); expect(b.requests.at(-1)?.operation).toBe(0x14);
  });
  it('does not retry or cancel a submitted handoff with an unknown outcome', async () => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x13) throw new RAMAuthTimeout('Disconnected'); return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('unconfirmed');
    expect(b.requests.filter(q => q.operation === 0x13)).toHaveLength(1); expect(b.requests.at(-1)?.operation).toBe(0x13);
  });
  it.each([NaN, 999, 56000])('rejects a nonfinite, regressing or expired host clock (%s)', async clock => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x11) b.time(clock); return response(q, r); });
    await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('clock changed'); expect(b.requests.at(-1)?.operation).toBe(0x14);
  });
  it('rejects lease renewal from traffic and single-use session reuse', async () => {
    const b = await bench(); b.intercept((q, r) => { if (q.operation === 0x11) put(r, 8, 60000); return response(q, r); });
    const session = b.make(); await expect(session.authorize(b.pkg, '1.1.1')).rejects.toThrow('lease');
    await expect(session.authorize(b.pkg, '1.1.1')).rejects.toThrow('fresh RAM');
  });
  it('rejects wrong owner, request, flags, reserved bytes and CRC with no packet confusion', async () => {
    const wire = ramAuthPacket(1, 1, ramOwner, new Uint8Array(128), true), decoded = decode(wire)!;
    for (const change of [(b: Uint8Array) => { b[5] = 2; }, (b: Uint8Array) => { b[28] = 1; }, (b: Uint8Array) => { put(b, 6, 161, 2); }, (b: Uint8Array) => { b.fill(0, 12, 28); }, (b: Uint8Array) => { b[0] = 0; }]) {
      const raw = decoded.raw.slice(); change(raw); put(raw, raw.length - 4, crc32(raw.slice(0, -4))); expect(decodeRAMAuth(sysex(6, 0x41, raw))).toBeNull();
    }
    const badCRC = wire.slice(); badCRC[badCRC.length - 3] ^= 1; expect(decodeRAMAuth(badCRC)).toBeNull();
    for (const mismatch of ['owner', 'request']) {
      const b = await bench(); b.intercept((q, r) => ramAuthPacket(q.operation, mismatch === 'request' ? q.request + 1 : q.request, mismatch === 'owner' ? 'f21bd365-bdec-4431-a811-ec12f3829c8d' : q.owner, r, true));
      await expect(b.make().authorize(b.pkg, '1.1.1')).rejects.toThrow('owner and request');
    }
  });
});
