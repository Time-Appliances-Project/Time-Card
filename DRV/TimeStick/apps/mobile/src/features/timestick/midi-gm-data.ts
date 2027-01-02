import { validGrandmasterRecord } from '../../../../../packages/timestick-client/gm-wire';
import type { MIDITimingStatus } from './native';

export function midiGrandmaster(status: MIDITimingStatus | null) {
  const rows = (status?.grandmaster?.snapshots ?? []).filter(validGrandmasterRecord), candidate = status?.grandmaster?.latest;
  const latest = validGrandmasterRecord(candidate) ? candidate : rows.at(-1);
  const fresh = status?.receiving === true && Number.isFinite(status.grandmaster?.ageSeconds) && status.grandmaster!.ageSeconds! >= 0 && status.grandmaster!.ageSeconds! < 2;
  return { rows, latest, fresh };
}
