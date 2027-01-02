import { midiStamp } from './measurements';
import type { PPSInputHistory, PPSInputSample } from './types';

const maxSamples = 12_000;
export const ppsCaptureStoragePrefix = 'timestick.pps-capture.v1.';

export type PPSCapture = PPSInputHistory & { missed: number; omitted: number };
export type SavedPPSCapture = PPSCapture & { savedAt: string };

function validSample(sample: PPSInputSample) {
  return !!sample && Number.isInteger(sample.pulse) && sample.pulse > 0 &&
    sample.pulse <= 0xffffffff && midiStamp(sample) !== null;
}

export function collectPPSCapture(previous: PPSCapture | null, history: PPSInputHistory): PPSCapture {
  const capture = previous?.id === history.id ? previous : {
    ...history, samples: [], missed: 0, omitted: 0,
  };
  let pulse = capture.samples.at(-1)?.pulse ?? 0;
  let missed = capture.missed;
  const received: PPSInputSample[] = [];
  for (const sample of history.samples) {
    if (!validSample(sample) || sample.pulse <= pulse) continue;
    missed += sample.pulse - pulse - 1;
    pulse = sample.pulse;
    received.push(sample);
  }
  if (!received.length) return capture;
  const samples = [...capture.samples, ...received];
  return { ...capture, samples: samples.slice(-maxSamples), missed,
    omitted: capture.omitted + Math.max(0, samples.length - maxSamples) };
}

export function readSavedPPSCapture(text: string | null): SavedPPSCapture | null {
  if (!text) return null;
  try {
    const capture: SavedPPSCapture = JSON.parse(text);
    if (!capture || typeof capture.id !== 'string' || !/^[\w-]{1,64}$/.test(capture.id) ||
        typeof capture.mac !== 'string' || !/^(?:[\da-f]{2}:){5}[\da-f]{2}$/i.test(capture.mac) ||
        !['ufl', 'gnss-header'].includes(capture.connector) || ![0, 1].includes(capture.polarity) ||
        typeof capture.savedAt !== 'string' || !Number.isFinite(Date.parse(capture.savedAt)) ||
        !Number.isSafeInteger(capture.missed) || capture.missed < 0 ||
        !Number.isSafeInteger(capture.omitted) || capture.omitted < 0 ||
        !Array.isArray(capture.samples) || !capture.samples.length || capture.samples.length > maxSamples ||
        !capture.samples.every((sample, i, rows) => validSample(sample) && (!i || sample.pulse > rows[i - 1].pulse))) return null;
    return capture;
  } catch {
    return null;
  }
}

export function ppsCaptureCSV(capture: PPSCapture): string {
  return ['pulse,seconds,nanoseconds,device_mac,connector,polarity',
    ...capture.samples.map(sample => [
      sample.pulse, sample.seconds, sample.nanoseconds, capture.mac, capture.connector,
      capture.polarity === 0 ? 'normal' : 'inverted',
    ].join(',')), '',
  ].join('\n');
}
