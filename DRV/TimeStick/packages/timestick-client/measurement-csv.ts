import type { MIDIGMRecord, MIDITimingRecord } from './types';

const columns = [
  'role', 'mac', 'domain', 'generation', 'sequence', 'elapsed_seconds', 'run_elapsed_seconds', 'received_at',
  'sync_sequence', 'delay_sequence', 'offset_ns', 'path_delay_ns', 'frequency_correction_ppb',
  't1_seconds', 't1_nanoseconds', 't2_seconds', 't2_nanoseconds',
  't3_seconds', 't3_nanoseconds', 't4_seconds', 't4_nanoseconds',
  'sync_timestamps', 'follow_ups', 'delay_requests', 'delay_responses', 'timestamp_errors',
] as const;

function csvField(value: number | string | undefined) {
  if (value === undefined) return '';
  const text = String(value);
  return /[",\r\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
}

export function measurementCSV(follower: readonly MIDITimingRecord[], grandmaster: readonly MIDIGMRecord[]) {
  const rows = [...follower, ...grandmaster].sort((a, b) =>
    (a.relativeSeconds ?? Infinity) - (b.relativeSeconds ?? Infinity));
  const lines = rows.map(row => {
    const follower = row.kind === 'exchange' ? row : undefined;
    const grandmaster = row.kind === 'grandmaster' ? row : undefined;
    return [
      grandmaster ? 'grandmaster' : 'follower', row.mac, row.domain, row.generation, row.sequence,
      row.relativeSeconds, follower?.runElapsedSeconds, row.receivedAt, row.syncSequence, row.delaySequence,
      follower?.offsetNanoseconds, follower?.meanPathDelayNanoseconds, follower?.acknowledgedCorrectionPPB,
      row.t1?.seconds, row.t1?.nanoseconds, follower?.t2?.seconds, follower?.t2?.nanoseconds,
      follower?.t3?.seconds, follower?.t3?.nanoseconds, row.t4?.seconds, row.t4?.nanoseconds,
      grandmaster?.syncTimestampCount, grandmaster?.followUpDMACompletions, grandmaster?.delayRequestTimestampCount,
      grandmaster?.delayResponseDMACompletions, grandmaster?.timestampErrors,
    ].map(csvField).join(',');
  });
  return [columns.join(','), ...lines, ''].join('\r\n');
}
