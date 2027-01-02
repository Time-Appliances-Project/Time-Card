import type { MIDIGMRecord } from './types';
import { checkedRaw, hex, integer, mac, uint } from './wire';

export function grandmasterRaw(b: Uint8Array): MIDIGMRecord | null {
  if (b.length !== 94 || b[10] > 15 || ![0, 1, 2, 9].includes(b[74]) || b[75] !== 2 || b[82] > 1 || b[83] > 1 || b.slice(84).some(Boolean)) return null;
  const address = mac(b.slice(4, 10)); if (!address || uint(b, 80, 2) > 60) return null;
  for (const [flag, offset] of [[1, 16], [4, 30], [8, 40]]) {
    if (b[10] & flag ? uint(b, offset + 6) >= 1e9 : b.slice(offset, offset + 10).some(Boolean)) return null;
  }
  if (!(b[10] & 4) && uint(b, 26, 2) || !(b[10] & 8) && uint(b, 28, 2) || b[10] & 12 && !uint(b, 12) || b[10] & 4 && !uint(b, 50) || b[10] & 8 && !uint(b, 58)) return null;
  const row: MIDIGMRecord = { kind: 'grandmaster', profile: 'HardwareGM', sequence: uint(b, 0), mac: address, flags: b[10], domain: b[11], generation: uint(b, 12),
    hardwareTimestampClaims: !!(b[10] & 12), syncTimestampCount: uint(b, 50), followUpDMACompletions: uint(b, 54), delayRequestTimestampCount: uint(b, 58),
    delayResponseDMACompletions: uint(b, 62), ignoredRequests: uint(b, 66), timestampErrors: uint(b, 70), phase: b[74], error: uint(b, 76),
    remainingSeconds: uint(b, 80, 2), nominalAndBuffersRestored: b[82] === 1, armed: b[83] === 1, rawPayloadHex: hex(b) };
  const stamp = (at: number) => ({ seconds: integer(b, at, 6).toString(), nanoseconds: uint(b, at + 6) });
  if (b[10] & 1) row.clock = stamp(16);
  if (b[10] & 4) { row.syncSequence = uint(b, 26, 2); row.t1 = stamp(30); }
  if (b[10] & 8) { row.delaySequence = uint(b, 28, 2); row.t4 = stamp(40); }
  return row;
}
export function grandmasterTelemetry(wire: Uint8Array) {
  const raw = checkedRaw(wire, 3, 0x22, 94); return raw ? grandmasterRaw(raw) : null;
}
/** A stored/UI snapshot must agree with its validated raw hardware report. */
export function validGrandmasterRecord(input: unknown): input is MIDIGMRecord {
  if (!input || typeof input !== 'object') return false;
  const row = input as Record<string, unknown>, raw = row.rawPayloadHex;
  if (typeof raw !== 'string' || raw.length !== 188 || !/^[a-f0-9]+$/.test(raw) || ['t2', 't3', 'offsetNanoseconds', 'meanPathDelayNanoseconds', 'acknowledgedCorrectionPPB'].some(key => row[key] !== undefined)) return false;
  const decoded = grandmasterRaw(Uint8Array.from(raw.match(/../g)!, pair => parseInt(pair, 16))); if (!decoded) return false;
  for (const [key, value] of Object.entries(decoded)) {
    if (key === 'clock' || key === 't1' || key === 't4') {
      const stamp = row[key] as Record<string, unknown> | undefined;
      const expected = decoded[key];
      if (!stamp || !expected || stamp.seconds !== expected.seconds || stamp.nanoseconds !== expected.nanoseconds) return false;
    } else if (row[key] !== value) return false;
  }
  for (const key of ['clock', 't1', 't4', 'syncSequence', 'delaySequence'] as const) if (decoded[key] === undefined && row[key] !== undefined) return false;
  return true;
}
