import type { GNSSChunk, GNSSSnapshot, GNSSCommand } from '../../../../../packages/timestick-client/types';
export type { GNSSChunk, GNSSSnapshot, GNSSCommand } from '../../../../../packages/timestick-client/types';

type Position = {
  message: 'GGA' | 'RMC'; utc: string; valid: boolean; fix: string;
  latitude?: number; longitude?: number; satellites?: number; altitudeMeters?: number; hdop?: number;
};
type TimedPosition = Position & { received: number };
const digits = (s: string) => /^\d+(?:\.\d+)?$/.test(s);
function utc(value: string): string | null {
  if (!/^\d{6}(?:\.\d{1,9})?$/.test(value)) return null;
  const h = Number(value.slice(0, 2)), m = Number(value.slice(2, 4)), seconds = Number(value.slice(4));
  if (h > 23 || m > 59 || seconds >= 61 || (seconds >= 60 && (h !== 23 || m !== 59))) return null;
  return `${value.slice(0, 2)}:${value.slice(2, 4)}:${value.slice(4)}`;
}
function coordinate(value: string, direction: string, latitude: boolean): number | undefined {
  if (!(latitude ? /^\d{4}(?:\.\d+)?$/ : /^\d{5}(?:\.\d+)?$/).test(value) ||
    !(latitude ? ['N', 'S'] : ['E', 'W']).includes(direction)) return;
  const degrees = Number(value.slice(0, latitude ? 2 : 3)), minutes = Number(value.slice(latitude ? 2 : 3));
  if (minutes >= 60 || degrees > (latitude ? 90 : 180) || (degrees === (latitude ? 90 : 180) && minutes !== 0)) return;
  return (degrees + minutes / 60) * (direction === 'S' || direction === 'W' ? -1 : 1);
}

/** Receiver-reported GGA/RMC only. These fields never establish PTP lock or clock traceability. */
export function parseGNSSSentence(line: string): { checksum: boolean; position?: Position } {
  const match = /^\$([A-Z]{2}[A-Z]{3},[\x20-\x7e]{0,1000})\*([0-9A-Fa-f]{2})$/.exec(line);
  if (!match) return { checksum: false };
  let sum = 0; for (const c of match[1]) sum ^= c.charCodeAt(0);
  if (sum !== Number.parseInt(match[2], 16)) return { checksum: false };
  const fields = match[1].split(','), kind = fields[0].slice(2), time = utc(fields[1]) ?? '';
  if (kind === 'GGA' && fields.length >= 13 && /^[0-8]$/.test(fields[6])) {
    const quality = Number(fields[6]);
    if (quality !== 0 && !time) return { checksum: true };
    const latitude = coordinate(fields[2], fields[3], true), longitude = coordinate(fields[4], fields[5], false);
    const valid = quality !== 0 && latitude !== undefined && longitude !== undefined;
    const satellites = /^\d{1,3}$/.test(fields[7]) ? Number(fields[7]) : undefined;
    const hdop = digits(fields[8]) && Number(fields[8]) <= 99_999 ? Number(fields[8]) : undefined;
    const altitude = /^-?\d+(?:\.\d+)?$/.test(fields[9]) && fields[10] === 'M' && Math.abs(Number(fields[9])) <= 1e6 ? Number(fields[9]) : undefined;
    return { checksum: true, position: { message: 'GGA', utc: time, valid,
      fix: valid ? ['No fix', 'GNSS fix', 'Differential fix', 'Quality 3', 'RTK fixed', 'RTK float', 'Estimated', 'Manual', 'Simulated'][quality] : 'No fix',
      ...(valid ? { latitude, longitude, altitudeMeters: altitude, hdop } : {}), satellites } };
  }
  if (kind === 'RMC' && fields.length >= 10 && ['A', 'V'].includes(fields[2])) {
    if (fields[2] === 'A' && fields[12] !== 'N' && !time) return { checksum: true };
    const latitude = coordinate(fields[3], fields[4], true), longitude = coordinate(fields[5], fields[6], false);
    const valid = fields[2] === 'A' && fields[12] !== 'N' && latitude !== undefined && longitude !== undefined;
    return { checksum: true, position: { message: 'RMC', utc: time, valid,
      fix: !valid ? 'No fix' : fields[12] === 'E' ? 'Estimated' : fields[12] === 'S' ? 'Simulated' : 'Valid position',
      ...(valid ? { latitude, longitude } : {}) } };
  }
  return { checksum: true };
}

const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function rawBytes(base64: string): number[] | null {
  if (!base64.length || base64.length > 88 || base64.length % 4 || !/^[A-Za-z0-9+/]*={0,2}$/.test(base64)) return null;
  const result: number[] = [];
  for (let i = 0; i < base64.length; i += 4) {
    const a = alphabet.indexOf(base64[i]), b = alphabet.indexOf(base64[i + 1]);
    const c = base64[i + 2] === '=' ? 0 : alphabet.indexOf(base64[i + 2]);
    const d = base64[i + 3] === '=' ? 0 : alphabet.indexOf(base64[i + 3]);
    if (a < 0 || b < 0 || c < 0 || d < 0 || (base64[i + 2] === '=' && base64[i + 3] !== '=') ||
      (base64[i + 2] === '=' && (b & 15) !== 0) || (base64[i + 3] === '=' && base64[i + 2] !== '=' && (c & 3) !== 0)) return null;
    result.push((a << 2) | (b >> 4));
    if (base64[i + 2] !== '=') result.push(((b & 15) << 4) | (c >> 2));
    if (base64[i + 3] !== '=') result.push(((c & 3) << 6) | d);
  }
  return result.length <= 64 ? result : null;
}

/** Bounded, memory-only serial view. Data gaps discard partial sentences; no raw location data is persisted. */
export class GNSSMonitor {
  private session = '';
  private ordinal = 0;
  private deviceSequence: number | null = null;
  private raw: number[] = [];
  private line = '';
  private latest?: TimedPosition;
  private received?: number;
  private validSentences = 0;
  private invalidSentences = 0;
  private gaps = 0;
  private dropped = 0;

  clear() { this.session = ''; this.ordinal = 0; this.deviceSequence = null; this.raw = []; this.line = ''; this.latest = undefined;
    this.received = undefined; this.validSentences = 0; this.invalidSentences = 0; this.gaps = 0; this.dropped = 0; }

  update(snapshot?: GNSSSnapshot) {
    if (!snapshot) { this.clear(); return this.view(snapshot); }
    const session = `${snapshot.sessionID}:${snapshot.mac ?? ''}:${snapshot.generation ?? ''}`;
    if (session !== this.session) { this.clear(); this.session = session; }
    // Native history eviction is not wire loss if this view already consumed those chunks.
    // Unconsumed eviction is detected by the chunk ordinal gap below.
    const dropped = snapshot.droppedBytes;
    if (dropped > this.dropped) { this.line = ''; this.latest = undefined; this.gaps++; }
    this.dropped = dropped;
    for (const chunk of snapshot.chunks.slice(-256)) {
      if (!Number.isSafeInteger(chunk.sequence) || chunk.sequence <= this.ordinal) continue;
      const bytes = rawBytes(chunk.bytesBase64);
      if (!bytes || !Number.isFinite(chunk.receivedMonotonicMilliseconds) || chunk.receivedMonotonicMilliseconds < 0 ||
        !Number.isInteger(chunk.deviceSequence) || chunk.deviceSequence < 0 || chunk.deviceSequence > 0xffffffff) continue;
      if (chunk.discontinuity || (this.ordinal && chunk.sequence !== this.ordinal + 1) ||
        (this.deviceSequence !== null && chunk.deviceSequence !== this.deviceSequence + 1)) {
        this.line = ''; this.latest = undefined; this.gaps++;
      }
      this.ordinal = chunk.sequence; this.deviceSequence = chunk.deviceSequence;
      this.received = chunk.receivedMonotonicMilliseconds;
      this.raw = [...this.raw, ...bytes].slice(-2048);
      for (const byte of bytes) {
        if (byte === 36) { this.line = '$'; continue; }
        if (byte === 10) {
          if (this.line) {
            const decoded = parseGNSSSentence(this.line.replace(/\r$/, ''));
            if (decoded.checksum) this.validSentences++; else this.invalidSentences++;
            if (decoded.position) this.latest = { ...decoded.position, received: chunk.receivedMonotonicMilliseconds };
          }
          this.line = ''; continue;
        }
        if (!this.line) continue;
        if (this.line.length >= 1024 || (byte !== 13 && (byte < 32 || byte > 126))) { this.line = ''; this.invalidSentences++; }
        else this.line += String.fromCharCode(byte);
      }
    }
    return this.view(snapshot);
  }

  private view(snapshot?: GNSSSnapshot) {
    const statusFresh = Number.isFinite(snapshot?.statusAgeSeconds) && snapshot!.statusAgeSeconds! >= 0 && snapshot!.statusAgeSeconds! < 3;
    const age = this.latest && this.received !== undefined && Number.isFinite(snapshot?.lastRXAgeSeconds) && snapshot!.lastRXAgeSeconds! >= 0
      ? (this.received - this.latest.received) / 1000 + snapshot!.lastRXAgeSeconds! : null;
    const live = snapshot?.availability === 'available' && snapshot.active && statusFresh && age !== null && age >= 0 && age < 5;
    return { live, position: this.latest ? { ...this.latest } : null, positionAgeSeconds: age,
      validSentences: this.validSentences, invalidSentences: this.invalidSentences, gaps: this.gaps,
      text: this.raw.map(byte => byte === 10 ? '\n' : byte === 13 ? '' : byte >= 32 && byte <= 126
        ? String.fromCharCode(byte) : `\\x${byte.toString(16).padStart(2, '0')}`).join(''),
      hex: this.raw.map(byte => byte.toString(16).padStart(2, '0')).join(' ') };
  }
}
