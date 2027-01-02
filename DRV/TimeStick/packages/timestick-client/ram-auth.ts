import { requireRAMAppVersion, signedRAMContents, type RAMManifest, type VerifiedRAMPackage } from '../timestick-firmware/ram-package';
import { crc32, decode, hex, mac, put, sysex, uint } from './wire';

/** TBA1 authorizes a RAM image before the resident loader hands USB to TVR1. */
export const RAMAuthOperation = { query: 1, claim: 2, begin: 0x10, chunk: 0x11, verify: 0x12, handoff: 0x13, cancel: 0x14, status: 0x15 } as const;
const operations = new Set<number>(Object.values(RAMAuthOperation));
export class RAMAuthTimeout extends Error {}
export class RAMAuthFailure extends Error {
  constructor(message: string, readonly status?: number) { super(message); }
}
const uuidBytes = (id: string) => {
  if (id.length !== 36 || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id) || /^0+$/.test(id.replaceAll('-', ''))) throw new RAMAuthFailure('A fresh nonzero owner UUID is required.');
  return Uint8Array.from(id.replaceAll('-', '').match(/../g)!, s => parseInt(s, 16));
};
export function ramAuthPacket(op: number, request: number, owner: string, body: Uint8Array = new Uint8Array(), response = false) {
  if (!operations.has(op) || !Number.isInteger(request) || request < 1 || request > 0xffffffff || body.length > 160) throw new RAMAuthFailure('Invalid RAM authorization packet.');
  const raw = new Uint8Array(36 + body.length);
  raw.set([84, 66, 65, 49, op, response ? 1 : 0]); put(raw, 6, body.length, 2); put(raw, 8, request);
  raw.set(uuidBytes(owner), 12); raw.set(body, 32); put(raw, raw.length - 4, crc32(raw.slice(0, -4)));
  return sysex(6, 0x41, raw);
}
export function decodeRAMAuth(wire: Uint8Array, response = true) {
  const decoded = decode(wire), b = decoded?.raw;
  if (!decoded || decoded.version !== 6 || decoded.kind !== 0x41 || !b || b.length < 36 || b.length > 196 ||
    hex(b.slice(0, 4)) !== '54424131' || !operations.has(b[4]) || b[5] !== (response ? 1 : 0) ||
    uint(b, 6, 2) > 160 || b.length !== 36 + uint(b, 6, 2) || uint(b, 8) === 0 ||
    !b.slice(12, 28).some(Boolean) || b.slice(28, 32).some(Boolean) || uint(b, b.length - 4) !== crc32(b.slice(0, -4))) return null;
  const id = hex(b.slice(12, 28));
  return { operation: b[4], request: uint(b, 8), owner: `${id.slice(0, 8)}-${id.slice(8, 12)}-${id.slice(12, 16)}-${id.slice(16, 20)}-${id.slice(20)}`, body: b.slice(32, -4) };
}
export type RAMAuthDevice = Readonly<{ mac: string; serial: string; hardwareRevision: string; imageABI: string;
  residentABI: number; bootloaderABI: number; minimumReleaseCounter: number; maximumCodeBytes: number;
  maximumDataBytes: number; maximumBssBytes: number; phase: number; remainingMilliseconds: number; signedRAMSupported: boolean }>;
function responseStatus(b: Uint8Array) {
  if (b.length < 2 || uint(b, 0, 2) > 9) throw new RAMAuthFailure('Malformed RAM authorization status.');
  const status = uint(b, 0, 2);
  if (status !== 0) throw new RAMAuthFailure(status === 9 ? 'The device requires a power reset before another load.' : `RAM authorization was refused (status ${status}).`, status);
}
function asciiToken(b: Uint8Array, at: number, size: number) {
  const bytes = b.slice(at, at + size), end = bytes.indexOf(0);
  if (end < 1 || bytes.slice(end).some(Boolean)) throw new RAMAuthFailure('Malformed RAM loader identity.');
  const value = String.fromCharCode(...bytes.slice(0, end));
  if (value.trim() !== value || !/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(value)) throw new RAMAuthFailure('Malformed RAM loader identity.');
  return value;
}
export function ramAuthDevice(b: Uint8Array): RAMAuthDevice {
  responseStatus(b);
  const address = mac(b.slice(36, 42));
  if (b.length !== 128 || uint(b, 2, 2) !== 1 || b[4] > 6 || b[5] > 1 || uint(b, 6, 2) !== 128 ||
    uint(b, 8) > 60000 || (b[5] === 1 && uint(b, 12) === 0) || uint(b, 16, 2) < 2 || uint(b, 20, 2) !== 2048 || uint(b, 22, 2) !== 384 ||
    uint(b, 24) < 132 || uint(b, 24) > 0x11000 || uint(b, 28) < 4 || uint(b, 28) > 0x1000 ||
    uint(b, 32) < uint(b, 28) || uint(b, 32) > 0x3400 || !address || b.slice(122).some(Boolean)) throw new RAMAuthFailure('Unsupported RAM authorization capabilities.');
  return Object.freeze({ mac: address, serial: asciiToken(b, 42, 32), hardwareRevision: asciiToken(b, 74, 16), imageABI: asciiToken(b, 90, 32),
    residentABI: uint(b, 16, 2), bootloaderABI: uint(b, 18, 2), minimumReleaseCounter: uint(b, 12),
    maximumCodeBytes: uint(b, 24), maximumDataBytes: uint(b, 28), maximumBssBytes: uint(b, 32),
    phase: b[4], remainingMilliseconds: uint(b, 8), signedRAMSupported: b[5] === 1 });
}
function ack(b: Uint8Array, length: number, phase: number, received: number) {
  responseStatus(b);
  if (b.length !== length || b[2] !== phase || b[3] !== 0 || uint(b, 4, 2) !== received || uint(b, 6, 2) !== 0 || uint(b, 8) > 60000) throw new RAMAuthFailure('Unexpected RAM authorization acknowledgement.');
  return uint(b, 8);
}
export function signedRAMTransferManifest(m: RAMManifest, address: string) {
  const bytes = new Uint8Array(54), macBytes = Uint8Array.from(address.split(':'), x => parseInt(x, 16));
  if (!mac(macBytes) || address !== mac(macBytes)) throw new RAMAuthFailure('Invalid Time Stick hardware address.');
  bytes.set(macBytes); put(bytes, 6, m.codeLength); put(bytes, 10, m.dataLength); put(bytes, 14, m.bssLength);
  bytes.set(Uint8Array.from(m.versionBytes.match(/../g)!, x => parseInt(x, 16)), 18);
  bytes.set(Uint8Array.from(m.payloadSHA256.match(/../g)!, x => parseInt(x, 16)), 22); return bytes;
}
export type RAMAuthHandoff = Readonly<{ owner: string; lastRequestID: number; device: RAMAuthDevice; transferManifest: Uint8Array;
  remainingMilliseconds: number; deadlineMilliseconds: number; handoffAcknowledged: true; bootVerified: false }>;
export type RAMAuthOptions = {
  /** Throws RAMAuthTimeout only after a bounded wait with no matching response. */
  exchange: (wire: Uint8Array) => Promise<Uint8Array>;
  owner: string; now: () => number; cancelled: () => boolean;
  progress?: (phase: string, committed: number, total: number) => void;
};
/** Single-use, no production trust keys or transport admission are enabled here. */
export class RAMAuthorizationSession {
  private sequence = 0;
  private used = false;
  constructor(private readonly options: RAMAuthOptions) { uuidBytes(options.owner); }
  async authorize(pkg: VerifiedRAMPackage, appVersion: string, expected: { mac?: string; serial?: string } = {}): Promise<RAMAuthHandoff> {
    if (this.used) throw new RAMAuthFailure('Start a fresh RAM authorization session.');
    this.used = true;
    requireRAMAppVersion(pkg, appVersion);
    const { manifestBytes, manifestHash, signature } = signedRAMContents(pkg), m = pkg.manifest;
    const auth = new Uint8Array(manifestBytes.length + signature.length); auth.set(manifestBytes); auth.set(signature, manifestBytes.length);
    const owner = this.options.owner.toLowerCase(), start = this.options.now(); let previous = start, claimed = false, handed = false, lease = 60000;
    const progress = (phase: string, received = 0) => this.options.progress?.(phase, received, auth.length);
    const active = () => {
      if (this.options.cancelled()) throw new RAMAuthFailure('RAM authorization was cancelled.');
      const t = this.options.now();
      if (!Number.isFinite(t) || !Number.isFinite(start) || t < previous || t - start >= 55000) throw new RAMAuthFailure('The RAM authorization window expired or its clock changed.');
      previous = t;
    };
    const request = (op: number, body: Uint8Array = new Uint8Array()) => {
      if (this.sequence >= 0xffffffff) throw new RAMAuthFailure('RAM authorization sequence exhausted.');
      const id = ++this.sequence;
      return { op, id, wire: ramAuthPacket(op, id, owner, body) };
    };
    const exchange = async (q: ReturnType<typeof request>, retry = false, cleanup = false) => {
      if (!cleanup) active();
      let wire: Uint8Array;
      try { wire = await this.options.exchange(q.wire.slice()); }
      catch (error) {
        if (!retry || !(error instanceof RAMAuthTimeout)) throw error;
        active(); wire = await this.options.exchange(q.wire.slice());
      }
      const r = decodeRAMAuth(wire);
      if (!r || r.operation !== q.op || r.request !== q.id || r.owner !== owner) throw new RAMAuthFailure('The RAM reply does not match this owner and request.');
      if (!cleanup && !handed) active();
      return r.body;
    };
    const checkLease = (value: number) => { if (value < 1 || value > lease) throw new RAMAuthFailure('The RAM authorization lease changed unexpectedly.'); lease = value; };
    const compatible = (d: RAMAuthDevice) => {
      if (!d.signedRAMSupported || d.hardwareRevision !== m.hardwareRevision || d.imageABI !== m.imageABI ||
        d.residentABI < m.minimumRAMLoaderABI || d.bootloaderABI < m.minimumBootloaderABI || d.minimumReleaseCounter > m.releaseCounter ||
        d.maximumCodeBytes < m.codeLength || d.maximumDataBytes < m.dataLength || d.maximumBssBytes < m.bssLength ||
        (expected.mac !== undefined && d.mac !== expected.mac.toLowerCase()) || (expected.serial !== undefined && d.serial !== expected.serial)) throw new RAMAuthFailure('This RAM release is not admitted for the connected Time Stick.');
    };
    try {
      active(); progress('identifying');
      const device = ramAuthDevice(await exchange(request(RAMAuthOperation.query))); compatible(device);
      if (device.phase !== 0) throw new RAMAuthFailure('The RAM loader is already owned or unavailable.');
      const claim = new Uint8Array(48); claim.set(uuidBytes(m.packageId)); claim.set(manifestHash, 16);
      // If the reply is lost, cleanup still addresses only this fresh owner UUID.
      claimed = true;
      const acquired = ramAuthDevice(await exchange(request(RAMAuthOperation.claim, claim), true)); compatible(acquired);
      if (acquired.phase !== 1 || Object.keys(device).some(k => !['phase', 'remainingMilliseconds'].includes(k) && device[k as keyof RAMAuthDevice] !== acquired[k as keyof RAMAuthDevice])) throw new RAMAuthFailure('The RAM device changed during authorization.');
      checkLease(acquired.remainingMilliseconds); progress('authorizing');
      const begin = new Uint8Array(4); put(begin, 0, manifestBytes.length, 2); put(begin, 2, signature.length, 2);
      checkLease(ack(await exchange(request(RAMAuthOperation.begin, begin)), 12, 2, 0));
      for (let offset = 0; offset < auth.length; offset += 128) {
        const end = Math.min(auth.length, offset + 128), chunk = new Uint8Array(2 + end - offset); put(chunk, 0, offset, 2); chunk.set(auth.slice(offset, end), 2);
        checkLease(ack(await exchange(request(RAMAuthOperation.chunk, chunk), true), 12, 2, end)); progress('authorizing', end);
      }
      const ready = await exchange(request(RAMAuthOperation.verify)); checkLease(ack(ready, 66, 3, auth.length));
      const transferManifest = signedRAMTransferManifest(m, device.mac);
      if (hex(ready.slice(12)) !== hex(transferManifest)) throw new RAMAuthFailure('The resident authorized a different RAM image.');
      active(); progress('handoff', auth.length); handed = true;
      // HANDOFF is never retried or cancelled because USB ownership may have moved.
      const final = await exchange(request(RAMAuthOperation.handoff)); checkLease(ack(final, 12, 4, auth.length));
      return Object.freeze({ owner, lastRequestID: this.sequence, device: acquired, transferManifest, remainingMilliseconds: lease, deadlineMilliseconds: start + 55000, handoffAcknowledged: true, bootVerified: false });
    } catch (error) {
      let cancelled = false;
      if (claimed && !handed && !(error instanceof RAMAuthFailure && error.status === 9)) {
        try { const reply = await exchange(request(RAMAuthOperation.cancel), false, true); cancelled = ack(reply, 12, 5, 0) === 0; } catch { /* Never infer fallback without its acknowledgement. */ }
      }
      progress(handed ? 'handoff-unconfirmed' : cancelled ? 'cancelled' : 'failed');
      if (handed) throw new RAMAuthFailure('RAM handoff was submitted but its outcome is unconfirmed. It was not retried. Reconnect and identify Time Stick before continuing.');
      throw error;
    }
  }
}
