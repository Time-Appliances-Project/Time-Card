import { followerSamples, timingExchanges } from './measurements';
import type { PPSCapture } from './pps-capture';
import type { MIDIClockStamp, MIDITimingRecord, PPSInputSample } from './types';
import { telemetrySummary } from '../timing-lab/telemetry';

const secondNs = 1_000_000_000;
const halfSecondNs = secondNs / 2;
const windowNs = 30n * BigInt(secondNs);

export function ppsPhaseNs(nanoseconds: number, adjustmentNs: number) {
  const shifted = (nanoseconds + adjustmentNs) % secondNs;
  return shifted < -halfSecondNs ? shifted + secondNs : shifted >= halfSecondNs ? shifted - secondNs : shifted;
}

export function nearPPSHalfSecond(samples: readonly PPSInputSample[]) {
  const recent = samples.slice(-3);
  return recent.length === 3 && recent.every(sample => Math.abs(sample.nanoseconds - halfSecondNs) <= 10_000_000);
}

function clockNs(stamp: MIDIClockStamp) {
  return BigInt(stamp.seconds) * BigInt(secondNs) + BigInt(stamp.nanoseconds);
}

export function ppsPhaseComparison(
  capture: PPSCapture,
  adjustmentNs: number,
  generation: number | undefined,
  exchanges: readonly MIDITimingRecord[] = [],
) {
  const last = capture.samples.at(-1);
  if (!last) return null;

  const end = clockNs(last);
  let start = end;
  let discontinuity = false;
  const phases = [ppsPhaseNs(last.nanoseconds, adjustmentNs)];
  for (let index = capture.samples.length - 2; index >= 0; index--) {
    const sample = capture.samples[index], stamp = clockNs(sample);
    if (end - stamp > windowNs) break;
    if (stamp >= start) { discontinuity = true; break; }
    start = stamp;
    phases.push(ppsPhaseNs(sample.nanoseconds, adjustmentNs));
  }

  // A circular mean preserves the phase near the half-second boundary.
  let sine = 0, cosine = 0, squared = 0;
  for (const phase of phases) {
    const angle = phase * (2 * Math.PI / secondNs);
    sine += Math.sin(angle);
    cosine += Math.cos(angle);
    squared += phase ** 2;
  }
  const mean = Math.hypot(sine, cosine) <= 1e-12 * phases.length ? null
    : ppsPhaseNs(Math.atan2(sine, cosine) * (secondNs / (2 * Math.PI)), 0);
  const rows = generation === undefined || start === end || discontinuity ? [] : timingExchanges(exchanges
    .filter(row => row.generation === generation && row.mac === capture.mac))
    .filter(row => {
      const stamp = clockNs(row.t2!); // The follower's Sync receive timestamp uses the local PPS clock.
      return stamp >= start && stamp <= end;
    });
  return {
    pulses: phases.length,
    latestNs: phases[0],
    meanNs: mean,
    rmsNs: Math.sqrt(squared / phases.length),
    discontinuity,
    ptp: telemetrySummary(followerSamples(rows)),
  };
}
