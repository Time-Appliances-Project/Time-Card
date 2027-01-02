import { crc32, decode, hex, mac, put, sysex, uint } from './wire';
import { unbase64 } from './port';

export function updatePacket(ram: boolean, op: number, request: number, owner: string, body: Uint8Array) {
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(owner) || !Number.isInteger(request) || request < 1 || request > 0xffffffff || body.length > (ram ? 160 : 384) || !(ram ? [1, 2, 3, 4, 5, 6, 7] : [1, 2, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27]).includes(op)) throw new Error('Invalid firmware request.');
  if (!ram && op === 26 && (body.length || !/[1-9a-f]/i.test(owner))) throw new Error('Invalid confirmed firmware restart.');
  if (!ram && op === 27 && (body.length !== 6 || !mac(body) || !/[1-9a-f]/i.test(owner))) throw new Error('Invalid Timing mode selection.');
  const b = new Uint8Array(36 + body.length);
  b.set(ram ? [84, 86, 82, 49] : [84, 85, 80, 49]); b[4] = op; put(b, 6, body.length, 2); put(b, 8, request);
  b.set(owner.replaceAll('-', '').match(/../g)!.map(x => parseInt(x, 16)), 12); b.set(body, 32); put(b, b.length - 4, crc32(b.slice(0, -4)));
  return sysex(ram ? 5 : 4, ram ? 0x40 : 0x30, b);
}
export function updateReply(wire: Uint8Array, ram: boolean, op: number, request: number, owner: string) {
  const d = decode(wire); if (!d || d.version !== (ram ? 5 : 4) || d.kind !== (ram ? 0x40 : 0x30)) return null;
  const b = d.raw;
  if (b.length < 36 || hex(b.slice(0, 4)) !== (ram ? '54565231' : '54555031') || b[4] !== op || b[5] !== 1 || uint(b, 8) !== request || hex(b.slice(12, 28)) !== owner.replaceAll('-', '').toLowerCase() || b.slice(28, 32).some(x => x !== 0) || uint(b, 6, 2) > (ram ? 160 : 384) || b.length !== 36 + uint(b, 6, 2) || uint(b, b.length - 4) !== crc32(b.slice(0, -4))) return null;
  return b.slice(32, -4);
}
export async function ramImage(json: string, sha: (bytes: Uint8Array) => Promise<string>) {
  if (json.length > 110000) throw new Error('RAM package exceeds size limit.');
  const f = JSON.parse(json), m = unbase64(f.manifestBase64, 54), p = unbase64(f.payloadBase64, 0x12000);
  const code = uint(m, 6), data = uint(m, 10), bss = uint(m, 14), address = mac(m.slice(0, 6));
  if (f.format !== 'timestick-pinned-ram-v1' || m.length !== 54 || !address || code < 132 || code > 0x11000 || code % 4 || data < 1 || data > 0x1000 || data % 4 || bss < data || bss > 0x3400 || p.length !== code + data || hex(p.slice(code, code + 4)) !== hex(m.slice(18, 22)) || await sha(p) !== hex(m.slice(22))) throw new Error('RAM package identity, memory layout or SHA-256 verification failed.');
  return { manifest: m, payload: p, summary: { mac: address, version: hex(m.slice(18, 22)), sha256: hex(m.slice(22)), bytes: p.length, storage: 'ram' as const } };
}
// An explicit unsupported QUERY may have no image metadata after a RAM boot.
// This classifies denial only and never constructs an installable device record.
export function unavailableDeviceMAC(b: Uint8Array) {
  if (b.length !== 278 || uint(b, 0, 2) !== 2 || ![1, 2].includes(uint(b, 2, 2)) || uint(b, 4) !== 0) return null;
  return mac(b.slice(32, 38));
}
export function deviceInfo(b: Uint8Array, now: number) {
  const token = (at: number, size: number) => { const raw = b.slice(at, at + size), end = raw.indexOf(0), n = end < 0 ? size : end;
    const text = String.fromCharCode(...raw.slice(0, n)); if (!/^[A-Za-z0-9_.-]+$/.test(text) || raw.slice(n).some(x => x !== 0)) throw new Error('Invalid updater identity.'); return text; };
  const caps = uint(b, 4), address = mac(b.slice(32, 38));
  if (!Number.isFinite(now) || now < 0 || b.length !== 278 || uint(b, 0, 2) !== 0 || ![1, 2].includes(uint(b, 2, 2)) || caps > 63 || !address || b[20] > 2 || b[21] > 1 || b[22] > 1 || b[23] > 1 || uint(b, 12) < 1 || uint(b, 12) > 98304 || uint(b, 16, 2) < 1 || uint(b, 16, 2) > 256 || uint(b, 18, 2) < 1 || uint(b, 18, 2) > 2048) throw new Error('Invalid updater capabilities.');
  return { serial: token(38, 32), mac: address, model: token(70, 16), chip: token(86, 16), hardwareRevision: token(102, 16), imageABI: token(118, 32), imageVersion: token(150, 32),
    recoveryBootHold: uint(b, 2, 2) === 2 && b[20] === 2 && b[22] === 1 && b[23] === 1 &&
      hex(b.slice(246)) === '11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7',
    imageSHA256: hex(b.slice(182, 214)), confirmedImageSHA256: hex(b.slice(214, 246)), recoveryImageSHA256: hex(b.slice(246)), releaseCounter: uint(b, 24), confirmedReleaseCounter: uint(b, 28),
    updaterABI: uint(b, 8, 2), bootloaderABI: uint(b, 10, 2), recoveryProtocol: 'tstk-ab-v1' as const, recoveryIdentityScope: (uint(b, 2, 2) === 2 ? 'resident-chain-v1' : 'factory-only-v1') as 'resident-chain-v1' | 'factory-only-v1', recoveryEntry: !!(caps & 32), trialConfirmation: !!(caps & 16), inactiveSlotStaging: !!(caps & 1), atomicActivation: !!(caps & 2), protectedRecovery: !!(caps & 4), trialBootRollback: !!(caps & 8),
    rollbackTrigger: (b[21] ? 'watchdog' : 'next-boot') as 'watchdog' | 'next-boot', bootState: (['confirmed', 'trial', 'rescue'] as const)[b[20]], maximumImageBytes: uint(b, 12), maximumChunkBytes: uint(b, 16, 2), maximumManifestBytes: uint(b, 18, 2), timingIdle: b[22] === 1, cleanupConfirmed: b[23] === 1, observedAtMilliseconds: now };
}
