import { checkedRaw, checkedSysex, mac, put, uint } from './wire';

/** Read-only firmware 73 PHC/USB capture. It is not a host cross-timestamp. */
export type DevicePTMCapture = {
  status: number; flags: number; generation: number; sequence: number;
  arrivalMilliseconds: number; captureWindowNs?: number; deviceMidpointNs?: string; usbCounter?: number;
};
export function ptmCommand(nonce: number, sequence: number, op: 1 | 9, address: Uint8Array) {
  if (!Number.isInteger(nonce) || nonce < 1 || nonce > 0xffffffff || !Number.isInteger(sequence) || sequence < 1 || sequence > 0xfffffffe || !mac(address) || ![1, 9].includes(op)) throw new Error('Invalid read-only PTM request.');
  const b = new Uint8Array(22); put(b, 0, nonce); put(b, 4, sequence); b[8] = op; b[9] = 1; b.set(address, 16);
  return checkedSysex(6, 0x40, b);
}
export function ptmReply(wire: Uint8Array, nonce: number, sequence: number, op: 1 | 9, address: string) {
  const capture = wire[6] === 0x44;
  const b = checkedRaw(wire, 6, capture ? 0x44 : 0x41, capture ? 88 : 80);
  if (!b || uint(b, 0) !== nonce || uint(b, 4) !== sequence || b[8] !== op || mac(b.slice(capture ? 10 : 32, capture ? 16 : 38)) !== address) return null;
  if (capture) return op === 9 && b[9] === 0 ? b : null;
  if (b[9] > 5 || b[10] > 3 || b[11] > 1 || b[26] || b[27] || b[40] !== 1 || b[41] > 15 || uint(b, 42, 2) > 15 || b.slice(44, 48).some(Boolean) || b[48] > 2 || b[49] > 1 || b[50] > 1 || b[51] > 1 || b[68] > 1 || b[69] || b[76] > 4 || b[77] !== 7 || b[78] > 31 || b[79]) return null;
  return b;
}
export function devicePTMCapture(b: Uint8Array, arrivalMilliseconds: number): DevicePTMCapture {
  if (b.length !== 88 || b[8] !== 9 || b[9] !== 0 || !Number.isFinite(arrivalMilliseconds)) throw new Error('Invalid PTM capture reply.');
  const status = uint(b, 16), flags = uint(b, 20), generation = uint(b, 24), sequence = uint(b, 28);
  if (status > 7 || flags > 15) throw new Error('Invalid PTM capture status.');
  const result: DevicePTMCapture = { status, flags, generation, sequence, arrivalMilliseconds };
  if (status === 0) {
    const counter = uint(b, 60), beforeNanos = uint(b, 48), afterNanos = uint(b, 64);
    const before = BigInt(uint(b, 52, 6)) * 1000000000n + BigInt(beforeNanos);
    const after = BigInt(uint(b, 68, 6)) * 1000000000n + BigInt(afterNanos), width = after - before;
    if (flags !== 15 || sequence === 0 || (uint(b, 36) & 7) !== 7 || uint(b, 40) === 0 || uint(b, 44) < 1 || uint(b, 44) > 32 || uint(b, 56) > 65535 || uint(b, 72) > 65535 || beforeNanos >= 1e9 || afterNanos >= 1e9 || counter >>> 27 || (counter & 8191) >= 7500 || width <= 0n || width > 5000n || (uint(b, 76) & 0x1000003) !== 0x1000000 || (uint(b, 80) & 0x1000003) !== 0x1000000 || uint(b, 84) < 1 || uint(b, 84) > 512) throw new Error('PTM capture failed its clock, counter or DMA checks.');
    result.deviceMidpointNs = (before + width / 2n).toString(); result.captureWindowNs = Number(width); result.usbCounter = counter;
  }
  return result;
}
export function devicePTMStatus(capture: DevicePTMCapture, nowMilliseconds: number) {
  const ageSeconds = Math.max(0, nowMilliseconds - capture.arrivalMilliseconds) / 1000;
  const valid = capture.status === 0 && ageSeconds <= 2.5;
  const names = ['captured', 'not-ready', 'busy', 'timeout', 'engine-fault', 'invalid-clock', 'invalid-counter', 'invalid-window'];
  return { state: ageSeconds > 2.5 ? 'stale' : names[capture.status], supported: true, valid, ageSeconds,
    generation: capture.generation, sequence: capture.sequence, superSpeed: !!(capture.flags & 1), usbActive: !!(capture.flags & 2), calibrated: (capture.flags & 12) === 12 && ageSeconds <= 2.5 ? true : undefined,
    hostCorrelated: false, atomicCapture: false as const, usedForClockFit: false,
    ...(valid ? { captureWindowNs: capture.captureWindowNs, usbCounter: capture.usbCounter } : {}) };
}
