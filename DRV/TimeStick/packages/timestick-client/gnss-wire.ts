import { checkedRaw, checkedSysex, mac, put, uint } from './wire';
export const baudRates = [9600, 19200, 38400, 57600, 115200];
export function gnssCommand(nonce: number, sequence: number, op: number, address: Uint8Array, value = 0) {
  if (!Number.isInteger(nonce) || nonce < 1 || nonce > 0xffffffff || !Number.isInteger(sequence) || sequence < 1 || sequence > 0xffffffff || !mac(address) || ![1, 2, 3, 4].includes(op) || !Number.isInteger(value) || value < 0 || value > 0xffffffff || (op === 2 ? !baudRates.includes(value) : op === 4 ? value === 0 : value !== 0)) throw new Error('Invalid GNSS request.');
  const b = new Uint8Array(22); put(b, 0, nonce); put(b, 4, sequence); b[8] = op; b[9] = 1; put(b, 12, value); b.set(address, 16); return checkedSysex(5, 0x40, b);
}
export function gnssReply(wire: Uint8Array) {
  const b = checkedRaw(wire, 5, 0x41, 48), address = b && mac(b.slice(32, 38));
  if (!b || !address || !uint(b, 0) || !uint(b, 4) || ![1, 2, 3, 4].includes(b[8]) || b[9] > 5 || b[10] > 2 || b[11] > 1 || b[26] || b[27] || b[40] !== 1 || b[41] > 15 || uint(b, 42, 2) > 15 || b.slice(44).some(x => x !== 0) || (uint(b, 12) !== 0 && !baudRates.includes(uint(b, 12))) || (b[10] !== 1 && (b[41] & 1))) return null;
  if (b[11] === 0 && (b[9] !== 2 || b[10] !== 0 || b[41] || uint(b, 42, 2))) return null;
  if (b[10] === 1 && (!b[11] || (b[41] & 7) !== 7 || !baudRates.includes(uint(b, 12)) || !uint(b, 28) || !uint(b, 38, 2))) return null;
  return { nonce: uint(b, 0), sequence: uint(b, 4), op: b[8], result: b[9], phase: b[10], supported: !!b[11], baud: uint(b, 12), rxBytes: uint(b, 16), dropped: uint(b, 20), generation: uint(b, 28), mac: address, flags: b[41] };
}
export function gnssChunk(wire: Uint8Array, version: 5 | 6 = 5) {
  const b = checkedRaw(wire, version, 0x42, 64), address = b && mac(b.slice(10, 16));
  if (!b || !address || !uint(b, 0) || !uint(b, 4) || b[8] < 1 || b[8] > 42 || b[9] > 3 || b.slice(20 + b[8]).some(x => x !== 0) || uint(b, 16) + b[8] > 0xffffffff) return null;
  return { generation: uint(b, 0), sequence: uint(b, 4), flags: b[9], mac: address, offset: uint(b, 16), bytes: b.slice(20, 20 + b[8]) };
}
