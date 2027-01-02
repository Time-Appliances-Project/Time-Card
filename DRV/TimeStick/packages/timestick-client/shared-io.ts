import type { GNSSCommand, GNSSSnapshot } from './types';
import { baudRates } from './gnss-wire';
import { checkedRaw, checkedSysex, integer, mac, put, uint } from './wire';

export const ioOperations = { identify: 1, start: 2, stop: 3, pps: 5, startTX: 6, write: 7, ptm: 8 } as const;
export function ioCommand(nonce: number, sequence: number, op: number, address: Uint8Array, value = 0, options?: GNSSCommand) {
  const b = new Uint8Array(22);
  if (!mac(address) || !nonce || !sequence || sequence >= 0xffffffff || !Number.isInteger(value) ||
      ![1, 2, 3, 4, 5, 6, 7, 8].includes(op)) throw new Error('Invalid shared I/O command.');
  put(b, 0, nonce); put(b, 4, sequence); b[8] = op; b[9] = 1; b.set(address, 16);
  if ([2, 6].includes(op) && !baudRates.includes(value)) throw new Error('Select a supported serial baud rate.');
  if (op === 4 && value <= 0) throw new Error('Missing I/O lease generation.');
  if (op === 5 && (value < 0 || value > 15 || (value & 3) === 3)) throw new Error('Invalid PPS configuration.');
  if (op === 6) {
    if (options?.headerOutputAcknowledged !== true) throw new Error('Acknowledge the shared header output direction before starting serial TX.');
    b[11] = 1;
  }
  put(b, 12, value);
  if (op === 7) {
    const text = (options?.hex ?? '').replace(/\s/g, '');
    if (!/^(?:[0-9a-fA-F]{2}){1,4}$/.test(text)) throw new Error('Enter one to four hexadecimal bytes.');
    b[10] = text.length / 2;
    for (let i = 0; i < b[10]; i++) b[12 + i] = parseInt(text.slice(i * 2, i * 2 + 2), 16);
  }
  return checkedSysex(6, 0x40, b);
}
export function ppsValue(o: GNSSCommand) {
  const modes = ['off', 'input', 'output'], mode = modes.indexOf(o.mode ?? '');
  if (mode < 0 || !['gnss-header', 'ufl'].includes(o.connector ?? '') || (o.polarity !== 0 && o.polarity !== 1)) throw new Error('Select the PPS direction, connector and polarity.');
  return mode === 0 ? 0 : mode | (o.connector === 'ufl' ? 4 : 0) | (o.polarity << 3);
}
export function ioStatus(wire: Uint8Array, nonce: number, seq: number, op: number, address: string) {
  const b = checkedRaw(wire, 6, 0x41, 80);
  if (!b || uint(b, 0) !== nonce || uint(b, 4) !== seq || b[8] !== op || mac(b.slice(32, 38)) !== address ||
      b[9] > 5 || b[10] > 3 || b[11] > 1 || b[26] || b[27] || b[40] !== 1 || b[41] > 15 || uint(b, 42, 2) > 15 ||
      b.slice(44, 48).some(Boolean) || b[48] > 2 || b[49] > 1 || b[50] > 1 || b[51] > 1 || b[68] > 1 || b[69] ||
      b[76] > 4 || b[77] !== 7 || b[78] > 31 || b[79] || uint(b, 56) >= 1e9) return null;
  const baud = uint(b, 12), phase = b[10], gen = uint(b, 28);
  if ((baud && !baudRates.includes(baud)) || (!b[11] && (b[9] !== 2 || phase || b[41] || uint(b, 42, 2))) ||
      ([1, 3].includes(phase) && (!b[11] || !gen || !baud || !uint(b, 38, 2))) ||
      (phase === 1 ? (b[41] & 7) !== 7 : (b[41] & 1) !== 0) || (phase === 3 && (b[41] & 7)) ||
      (b[51] && (!b[48] || uint(b, 70, 2) > 2500 || !uint(b, 52)))) return null;
  return b;
}
export function ioSnapshot(b: Uint8Array, prior: GNSSSnapshot, address: string): GNSSSnapshot {
  const lease = uint(b, 42, 2), ioActive = [1, 3].includes(b[10]) || !!b[48] || lease > 0;
  const fault = b[10] === 2 || !!b[68];
  const owns = prior.mayOwnRX && (ioActive || fault || b[9] !== 0);
  return { ...prior, availability: b[11] ? 'available' : 'unsupported', active: b[10] === 1, mayOwnIO: owns, mayOwnRX: owns,
    ioProtocolVersion: 6, mac: address, sharedControls: b[11] === 1 && b[78] === 31, serialMode: (['off','rx','fault','tx'] as const)[b[10]],
    baudRate: uint(b, 12) || undefined, supportedBaudRates: b[11] ? baudRates : [], framing: '8N1', generation: uint(b, 28),
    rxBytes: uint(b, 16), droppedBytes: uint(b, 20), leaseSeconds: lease, txAcceptedTotal: uint(b, 72), lastTXAccepted: b[76],
    pps: { mode: (['off','input','output'] as const)[b[48]], connector: b[49] ? 'ufl' : 'gnss-header', polarity: b[50],
      captureFresh: b[48] === 1 && !!b[51] && !fault, captureAgeSeconds: uint(b, 70, 2)/1000, observedCaptures: uint(b, 52),
      seconds: String(integer(b, 60, 6)), nanoseconds: uint(b, 56), fault } };
}
export function ioPTM(wire: Uint8Array, nonce: number, sequence: number, address: string): GNSSSnapshot['ptm'] | null {
  const b = checkedRaw(wire,6,0x43,84);
  if (!b || uint(b,0)!==nonce || uint(b,4)!==sequence || b[8]!==8 || b.slice(9,12).some(Boolean) ||
      mac(b.slice(76,82))!==address || String.fromCharCode(...b.slice(12,16))!=='UPT1' ||
      uint(b,16)!==(1|(72<<16)) || b[82] || b[83]) return null;
  const f=uint(b,20); if (f>255 || ((f&8) && (f&7)!==7)) return null;
  return {ageSeconds:0,superSpeed:!!(f&1),usbActive:!!(f&2),enabled:!!(f&4),linkDelayValid:!!(f&8),
    captureEnabled:!!(f&16),autoUpdate:!!(f&32),counterStable:!!(f&64),measurementOnly:!!(f&128),generation:uint(b,24),
    successfulMeasurements:uint(b,28),failedMeasurements:uint(b,32),rawLinkDelay:uint(b,40),rawPHCWords:[60,64,68].map(i=>uint(b,i)),crossTimestampQualified:false};
}
