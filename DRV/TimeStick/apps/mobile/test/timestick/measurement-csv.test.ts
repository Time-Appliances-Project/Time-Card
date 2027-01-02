import { expect, it } from 'vitest';
import { measurementCSV } from '../../../../packages/timestick-client/measurement-csv';
import type { MIDIGMRecord, MIDITimingRecord } from '../../../../packages/timestick-client/types';

it('exports both roles with precise PTP timestamps, zeros, and blank inapplicable fields', () => {
  const seconds = '281474976710655';
  const follower: MIDITimingRecord = {
    kind: 'exchange', sequence: 20, mac: '02:00:00:00:00:01', domain: 42, generation: 2,
    flags: 31, hardwareTimestampClaims: true, relativeSeconds: 4, runElapsedSeconds: 0,
    offsetNanoseconds: -1.25, meanPathDelayNanoseconds: 1250, acknowledgedCorrectionPPB: 0,
    t2: { seconds, nanoseconds: 0 }, t3: { seconds, nanoseconds: 999999999 },
  };
  const grandmaster: MIDIGMRecord = {
    kind: 'grandmaster', profile: 'HardwareGM', sequence: 6, mac: follower.mac, domain: 42, generation: 1,
    flags: 0, hardwareTimestampClaims: false, relativeSeconds: 2, armed: true, phase: 2, error: 0, remainingSeconds: 9,
    nominalAndBuffersRestored: false, syncTimestampCount: 6, followUpDMACompletions: 6,
    delayRequestTimestampCount: 4, delayResponseDMACompletions: 4, ignoredRequests: 0, timestampErrors: 0,
    rawPayloadHex: '',
  };
  const [header, first, second, end] = measurementCSV([follower], [grandmaster]).split('\r\n');
  const fields = header.split(',');
  const row = (line: string) => Object.fromEntries(line.split(',').map((field, i) => [fields[i], field]));
  expect(first.split(',')).toHaveLength(fields.length);
  expect(second.split(',')).toHaveLength(fields.length);
  expect(row(first)).toMatchObject({ role: 'grandmaster', delay_responses: '4', offset_ns: '', t2_seconds: '' });
  expect(row(second)).toMatchObject({
    role: 'follower', offset_ns: '-1.25', run_elapsed_seconds: '0', frequency_correction_ppb: '0',
    t2_seconds: seconds, t2_nanoseconds: '0', t3_seconds: seconds, t3_nanoseconds: '999999999', follow_ups: '',
  });
  expect(end).toBe('');
});
