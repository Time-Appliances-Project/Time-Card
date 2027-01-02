import type { TelemetrySample } from '../timing-lab/telemetry';
import type { MIDIClockStamp, MIDITimingRecord } from './types';

export function midiStamp(value: MIDIClockStamp | undefined): string | null {
  if (!value || typeof value.seconds !== 'string' || !/^(0|[1-9]\d{0,14})$/.test(value.seconds) || BigInt(value.seconds) > 0xffffffffffffn ||
    !Number.isInteger(value.nanoseconds) || value.nanoseconds < 0 || value.nanoseconds >= 1e9) return null;
  return `${value.seconds}.${String(value.nanoseconds).padStart(9, '0')}`;
}
export function validTimingExchange(row: MIDITimingRecord) {
  return row && typeof row === 'object' && typeof row.mac === 'string' && /^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$/i.test(row.mac) && row.kind === 'exchange' && row.flags === 31 && row.hardwareTimestampClaims &&
    [row.t1, row.t2, row.t3, row.t4].every(x => midiStamp(x) !== null) &&
    Number.isFinite(row.relativeSeconds) && row.relativeSeconds! >= 0 &&
    Number.isFinite(row.offsetNanoseconds) && Number.isFinite(row.meanPathDelayNanoseconds) && row.meanPathDelayNanoseconds! >= 0 &&
    Number.isInteger(row.acknowledgedCorrectionPPB) && Math.abs(row.acknowledgedCorrectionPPB!) <= 100000 &&
    [row.generation, row.syncSequence, row.delaySequence].every(x => Number.isInteger(x));
}
export function timingExchanges(exchanges: readonly MIDITimingRecord[] = []) {
  const rows: MIDITimingRecord[] = [], seen = new Set<string>();
  for (const row of exchanges) {
    if (!validTimingExchange(row)) continue;
    const key = `${row.mac}:${row.generation}:${row.syncSequence}:${row.delaySequence}:${midiStamp(row.t3)}`;
    if (seen.has(key) || (rows.length && row.relativeSeconds! <= rows.at(-1)!.relativeSeconds!)) continue;
    seen.add(key); rows.push(row);
  }
  return rows;
}

export function followerSamples(rows: readonly MIDITimingRecord[]): TelemetrySample[] {
  return rows.map(row => ({ seconds: row.relativeSeconds!, generation: row.generation,
    runElapsedSeconds: typeof row.runElapsedSeconds === 'number' && Number.isFinite(row.runElapsedSeconds)
      && row.runElapsedSeconds >= 0 && row.runElapsedSeconds <= row.relativeSeconds! ? row.runElapsedSeconds : undefined, offsetNs: row.offsetNanoseconds!,
    pathDelayNs: row.meanPathDelayNanoseconds!, correctionPpb: row.acknowledgedCorrectionPPB!, accepted: true, state: 'acquiring' }));
}
