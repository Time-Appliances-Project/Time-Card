import { ptpProgressRows } from '../../../../../packages/timestick-client/progress';
import type { MIDITimingStatus } from './native';

export function ptpProgress(status: MIDITimingStatus | null): string[] {
  return ptpProgressRows(status).map(row => row.text);
}
