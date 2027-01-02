import { describe, expect, it } from 'vitest';
import type { PPSInputHistory } from '../../../../packages/timestick-client/types';
import { collectPPSCapture, ppsCaptureCSV, readSavedPPSCapture } from '../../../../packages/timestick-client/pps-capture';

const sample = (pulse: number, nanoseconds = 123) => ({ pulse, seconds: '281474976710655', nanoseconds });
const history: PPSInputHistory = { id: 'input-1', mac: 'cc:47:92:00:32:4c', connector: 'ufl', polarity: 0, samples: [] };

describe('PPS input captures', () => {
  it('keeps hardware sequence order, flags missing pulses, and ignores repeated snapshots', () => {
    const first = collectPPSCapture(null, { ...history, samples: [sample(1), sample(2)] });
    const next = collectPPSCapture(first, { ...history, samples: [sample(2), sample(4), sample(5, 1e9)] });
    expect(next.samples.map(row => row.pulse)).toEqual([1, 2, 4]);
    expect(next.missed).toBe(1);
    expect(collectPPSCapture(next, { ...history, samples: [sample(2), sample(4)] })).toBe(next);
    const newInput = collectPPSCapture(next, { ...history, id: 'input-2', samples: [sample(1)] });
    expect(newInput).toMatchObject({ missed: 0, samples: [sample(1)] });
  });

  it('round-trips a saved capture and exports the exact device clock fields', () => {
    const capture = collectPPSCapture(null, { ...history, samples: [sample(1, 7)] });
    const saved = { ...capture, savedAt: '2026-12-01T08:00:00.000Z' };
    expect(readSavedPPSCapture(JSON.stringify(saved))).toEqual(saved);
    expect(readSavedPPSCapture(JSON.stringify({ ...saved, samples: [sample(1), sample(1)] }))).toBeNull();
    expect(ppsCaptureCSV(capture)).toBe('pulse,seconds,nanoseconds,device_mac,connector,polarity\n' +
      '1,281474976710655,7,cc:47:92:00:32:4c,ufl,normal\n');
  });
});
