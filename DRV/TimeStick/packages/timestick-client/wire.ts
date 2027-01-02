import type { MIDITimingRecord, MIDIControlStatus } from './types';

export const prefix = [0xf0, 0x7d, 0x54, 0x53, 0x4b];
export const uint = (b: Uint8Array, at: number, n = 4) => { let v = 0; for (let i = n - 1; i >= 0; i--) v = v * 256 + b[at + i]; return v; };
export const integer = (b: Uint8Array, at: number, n: number, signed = false) => {
  let v = 0n; for (let i = n - 1; i >= 0; i--) v = (v << 8n) | BigInt(b[at + i]);
  return signed && b[at + n - 1] & 128 ? v - (1n << BigInt(n * 8)) : v;
};
export function put(b: Uint8Array, at: number, value: number, n = 4) { for (let i = 0; i < n; i++) { b[at + i] = value & 255; value = Math.floor(value / 256); } }
export const hex = (b: Uint8Array) => Array.from(b, x => x.toString(16).padStart(2, '0')).join('');
export const mac = (b: Uint8Array) => b.length === 6 && !(b[0] & 1) && b.some(x => x !== 0) ? Array.from(b, x => x.toString(16).padStart(2, '0')).join(':') : null;
export function crc16(bytes: Uint8Array) { let v = 65535; for (const x of bytes) { v ^= x << 8; for (let i = 0; i < 8; i++) v = ((v << 1) ^ (v & 32768 ? 0x1021 : 0)) & 65535; } return v; }
export function crc32(bytes: Uint8Array) { let v = 0xffffffff; for (const x of bytes) { v ^= x; for (let i = 0; i < 8; i++) v = (v >>> 1) ^ ((v & 1) ? 0xedb88320 : 0); } return (v ^ 0xffffffff) >>> 0; }
export function sysex(version: number, kind: number, raw: Uint8Array) {
  return Uint8Array.from([...prefix, version, kind, ...Array.from(raw).flatMap(x => [x & 127, x >>> 7]), 0xf7]);
}
export function checkedSysex(version: number, kind: number, raw: Uint8Array) {
  const b = new Uint8Array(raw.length + 2); b.set(raw); put(b, raw.length, crc16(raw), 2); return sysex(version, kind, b);
}
export function decode(wire: Uint8Array): { version: number; kind: number; raw: Uint8Array } | null {
  if (wire.length < 8 || wire.length > 848 || wire.length % 2 || !prefix.every((x, i) => wire[i] === x) || wire.at(-1) !== 0xf7) return null;
  const raw = new Uint8Array((wire.length - 8) / 2);
  for (let at = 7, i = 0; at < wire.length - 1; at += 2, i++) { if (wire[at] > 127 || wire[at + 1] > 1) return null; raw[i] = wire[at] | wire[at + 1] << 7; }
  return { version: wire[5], kind: wire[6], raw };
}
export function checkedRaw(wire: Uint8Array, version: number, kind: number, length: number) {
  const d = decode(wire); if (!d || d.version !== version || d.kind !== kind || d.raw.length !== length + 2 || crc16(d.raw.slice(0, length)) !== uint(d.raw, length, 2)) return null;
  return d.raw.slice(0, length);
}
export class MIDIFramer {
  private partial: number[] = [];
  clear() { this.partial = []; }
  feed(bytes: Uint8Array) {
    const frames: Uint8Array[] = [];
    for (const byte of bytes) {
      if (byte >= 0xf8) continue;
      if (byte === 0xf0) { this.partial = [byte]; continue; }
      if (!this.partial.length) continue;
      if (this.partial.length >= 848 || (byte >= 128 && byte !== 0xf7)) { this.clear(); continue; }
      this.partial.push(byte);
      if (this.partial.length <= 5 && this.partial.some((v, i) => v !== prefix[i])) { this.clear(); continue; }
      if (byte === 0xf7) { frames.push(Uint8Array.from(this.partial)); this.clear(); }
    }
    return frames;
  }
}
export function telemetry(wire: Uint8Array): { raw: Uint8Array; record: MIDITimingRecord } | null {
  const b = checkedRaw(wire, 2, 0x10, 94); if (!b || ![0, 1, 3, 31].includes(b[10])) return null;
  const address = mac(b.slice(4, 10)); if (!address) return null;
  const stamp = (at: number) => ({ seconds: integer(b, at, 6).toString(), nanoseconds: uint(b, at + 6) });
  if ((b[10] & 1) && uint(b, 22) >= 1e9) return null;
  const record: MIDITimingRecord = { sequence: uint(b, 0), mac: address, flags: b[10], domain: b[11], generation: uint(b, 12),
    kind: b[10] === 31 ? 'exchange' : b[10] & 1 ? 'clock' : 'heartbeat', hardwareTimestampClaims: b[10] === 31 };
  if (b[10] & 1) record.clock = stamp(16);
  if (b[10] === 31) {
    const offset = integer(b, 70, 8, true), delay = integer(b, 78, 8, true), correction = Number(integer(b, 86, 4, true));
    if ([36, 46, 56, 66].some(at => uint(b, at) >= 1e9) || delay < 0n || Math.abs(correction) > 100000 || uint(b, 90) === 0) return null;
    Object.assign(record, { syncSequence: uint(b, 26, 2), delaySequence: uint(b, 28, 2), t1: stamp(30), t2: stamp(40), t3: stamp(50), t4: stamp(60),
      offsetNumerator: offset.toString(), delayNumerator: delay.toString(), offsetNanoseconds: Number(offset) / 131072,
      meanPathDelayNanoseconds: Number(delay) / 131072, acknowledgedCorrectionPPB: correction, addend: uint(b, 90) });
  } else if (b.slice(26).some(x => x !== 0)) return null;
  return { raw: b, record };
}
export const correctionAddend = (ppb: number) => 0x80000000 + Number(BigInt(0x80000000) * BigInt(ppb) / 1000000000n);
export function timingCommand(nonce: number, sequence: number, op: number, address: Uint8Array, extended = false, generation = 0,
  options: { profile?: number; rate?: number; correction?: number; sampleToken?: number; domain?: number } = {}) {
  const { profile = 1, rate = 0, correction = 0, sampleToken = 0, domain = 256 } = options;
  if (!Number.isInteger(nonce) || nonce < 1 || nonce > 0xffffffff || !Number.isInteger(sequence) || sequence < 1 || sequence >= 0xffffffff || ![1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11].includes(op) || !mac(address) || ![1, 2, 3, 4, 5].includes(profile) || (profile === 5 && ![2, 3, 4].includes(op)) ||
      ((profile === 4 || [3, 5, 6, 7, 8, 9, 10, 11].includes(op)) && extended) || !Number.isInteger(generation) || generation < 0 || generation > 0xffffffff ||
      ([4, 7].includes(op) ? !generation : op !== 10 && generation !== 0) || (op === 4 && !extended) ||
      (op === 5 ? ![0, 1, 2, 4].includes(rate) : rate !== 0) ||
      (op === 7 && (profile !== 3 || !Number.isInteger(correction) || Math.abs(correction) > 100000 || !Number.isInteger(sampleToken) || sampleToken < 0 || sampleToken > 0xffffffff))) throw new Error('Invalid timing command.');
  if (!Number.isInteger(domain) || domain < 0 || domain > 256 || op !== 11 && domain !== 256) throw new Error('Invalid PTP domain.');
  if ([9, 10].includes(op) && (profile !== 4 || !Number.isInteger(correction) || Math.abs(correction) > (op === 9 ? 100000 : 999999999) || !Number.isInteger(sampleToken) || sampleToken < 1 || sampleToken > 0xffffffff)) throw new Error('Invalid clock correction.');
  const b = new Uint8Array([7, 9, 10].includes(op) ? 30 : 22); put(b, 0, nonce); put(b, 4, sequence); b[8] = op; b[9] = profile; b[10] = 42; b[11] = extended ? 1 : 0;
  put(b, 12, op === 2 ? extended ? 15 : 60 : op === 4 ? generation : op === 5 ? rate : op === 11 ? domain : [7, 9, 10].includes(op) ? correction >>> 0 : 0); b.set(address, 16);
  if ([7, 9, 10].includes(op)) { put(b, 22, generation); put(b, 26, sampleToken); }
  return checkedSysex(3, 0x20, b);
}
export function timingReply(wire: Uint8Array): { raw: Uint8Array; nonce: number; mac: string; control: MIDIControlStatus } | null {
  const b = checkedRaw(wire, 3, 0x21, 32) ?? checkedRaw(wire, 3, 0x21, 44), address = b && mac(b.slice(22, 28));
  if (!b || !address || (b.length === 44) !== (b[8] === 7) || ![1, 2, 3, 4, 5, 6, 7, 9, 10, 11].includes(b[8]) || b[9] > 5 || ![0, 1, 2, 9].includes(b[10]) || ![1, 2, 3, 4].includes(b[11]) || b[30] > 1 || b[31] > 1) return null;
  if (b[8] === 11 ? b[29] !== 159 : b[8] === 5 ? b[29] !== 63 || b[21] !== 0 || ![1, 2, 4].includes(b[20]) :
      [9, 10].includes(b[8]) ? b[29] !== 127 || b[11] !== 4 : b[8] >= 6 ? b[29] !== 95 : !(b[11] === 1 ? [3, 7, 31] : b[11] === 2 ? [15, 31] : [31]).includes(b[29]) || b[8] === 4 && !(b[29] & 4)) return null;
  const ppb = b[8] === 7 ? Number(integer(b, 32, 4, true)) : 0;
  if (b[8] === 7 && b[9] === 0 && b[31] === 1 && (b[11] !== 3 || Math.abs(ppb) > 100000 || uint(b, 36) !== correctionAddend(ppb) || uint(b, 40) > 2000000000)) return null;
  const dual = (b[29] & 31) === 31, continuous = !!(b[29] & 4);
  return { raw: b, nonce: uint(b, 0), mac: address, control: { sequence: uint(b, 4), operation: b[8], result: b[9], phase: b[10], error: uint(b, 12), generation: uint(b, 16), remainingSeconds: b[8] === 5 ? 0 : uint(b, 20, 2), nominalAndBuffersRestored: b[30] === 1, armed: b[31] === 1,
    profile: b[11] === 4 ? 'HostClock' : b[11] === 2 ? 'HardwareGM' : b[11] === 3 ? 'AppServo' : 'PI', domain: b[28], domainSupported: b[8] === 11, maximumDurationSeconds: 60, continuousSupported: continuous, leaseSeconds: continuous ? 15 : 60,
    hardwareGrandmasterSupported: !!(b[29] & 8), dualRoleSupported: dual, supportedRoles: dual ? ['follower', 'grandmaster'] : [b[11] === 2 ? 'grandmaster' : 'follower'],
    ...(b[8] === 5 ? { exchangeRateSupported: true, exchangeRateHz: b[20] } : {}), ...(b[8] === 6 ? { appServoSupported: true } : {}),
    ...(b[8] === 7 && b[9] === 0 && b[31] === 1 && !uint(b, 12) ? { acknowledgedCorrectionPPB: ppb, addend: uint(b, 36), applicationDelayNs: uint(b, 40) } : {}) } };
}
