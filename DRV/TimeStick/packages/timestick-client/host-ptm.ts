import type { ClockSample } from './clock-fit';
import type { DevicePTMCapture } from './ptm-wire';

export type HostUSBFrame = { frame: number; reference: string; observed: string; uncertainty: number; generation: number };

export class PTMNotReady extends Error {}

export function captureReadinessError(linkCalibrated?: boolean) {
  if (linkCalibrated === false) return new PTMNotReady('Waiting for USB link-delay calibration.');
  if (linkCalibrated === true) return new PTMNotReady('USB link calibrated. Waiting for a usable hardware clock capture.');
  return new PTMNotReady('Waiting for a usable hardware clock capture. USB link calibration is unknown.');
}

export function correlateWindowsPTM(frame: HostUSBFrame, capture: DevicePTMCapture, start: bigint, clock: ClockSample): ClockSample {
  if (capture.status === 1 && (capture.flags & 3) === 3 && (capture.flags & 12) !== 12) throw captureReadinessError();
  if (!Number.isInteger(frame.frame) || frame.frame < 0 || frame.frame >= 16384 ||
      !Number.isSafeInteger(frame.uncertainty) || frame.uncertainty <= 0 || frame.uncertainty > 4e6 ||
      capture.status !== 0 || capture.usbCounter === undefined || capture.deviceMidpointNs === undefined ||
      !capture.captureWindowNs) throw new Error('USB PTM capture is unavailable.');
  const end = BigInt(frame.observed), reference = BigInt(frame.reference);
  if (end <= start || end - start > 150000000n || end - reference > 250000000n || reference > end + BigInt(frame.uncertainty)) {
    throw new Error('USB PTM reference is outside the capture interval.');
  }
  // The device tracks 14 bits of USB microframe number and a 60 MHz fraction.
  // Resolve the wrap before converting the difference to nanoseconds.
  const counter = capture.usbCounter;
  let delta = ((counter >>> 13) - frame.frame) * 375000 + (counter & 8191) * 50;
  if (delta > 3072000000) delta -= 6144000000;
  if (delta < -3072000000) delta += 6144000000;
  const midpoint = reference + BigInt(Math.round(delta / 3));
  const uncertainty = frame.uncertainty + Math.ceil(capture.captureWindowNs / 2) + 17;
  if (midpoint + BigInt(uncertainty) < start || midpoint - BigInt(uncertainty) > end) {
    throw new Error('The host and stick USB counters do not describe the same capture.');
  }
  return { ...clock, sent: start, received: end, midpoint, device: BigInt(capture.deviceMidpointNs),
    roundTrip: Number(end - start), uncertainty };
}
