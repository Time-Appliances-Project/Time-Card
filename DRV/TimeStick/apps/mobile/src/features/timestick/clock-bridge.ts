export type ClockBridgeDirection = 'fromStick' | 'toStick';
export type ClockPulseOptions = {
  audio: boolean; vibration: boolean; flashlight: boolean; durationMs: number;
  audioAdvanceMs: number; vibrationAdvanceMs: number; flashlightAdvanceMs: number;
};
export type ClockBridgeStatus = {
  active: boolean; state: string; direction: ClockBridgeDirection; locked: boolean;
  samples: number; driftPPM: number; estimatedUncertaintyNs?: number; fitResidualNs?: number;
  roundTripNs?: number; appliedPPB?: number; error?: string; pulseError?: string;
  clock?: { seconds: string; nanoseconds: number }; sourceScale: string;
  midiTimestampUsed?: boolean; systemClockChanged: false; physicalOnsetMeasured: false;
  clockTransport?: 'usbPTM' | 'usbMIDI'; hostOffsetNs?: number;
  absoluteAccuracyQualified?: boolean; systemClockDisciplineAvailable?: boolean;
  ptm?: { state: string; supported?: boolean; valid: boolean; ageSeconds?: number;
    captureWindowNs?: number; usbCounter?: number; generation?: number; sequence?: number;
    superSpeed?: boolean; usbActive?: boolean; calibrated?: boolean; clockReady?: boolean;
    hostCorrelated: boolean; atomicCapture: false; usedForClockFit: boolean;
    requestBoundNs?: number; accuracyQualified?: boolean };
  ptmError?: string; hostPTMError?: string;
  pulses: { active: boolean; scheduled: number; audioPlayedBack?: number; audioEstimated?: boolean; hapticMisses?: number; flashPermission?: boolean; hapticStarts?: number; hapticFinished?: number; torchOnCommands?: number; torchMisses?: number; sampleRate: number; audioPresentationLatencyMs: number | null;
    capabilities: { audio: boolean; vibration: boolean; flashlight: boolean } };
};
// A negative Android camera probe is inconclusive until the user can grant
// permission and retry discovery. Other platforms report fixed capabilities.
export function pulseOutputSelectable(key: 'audio' | 'vibration' | 'flashlight',
  capabilities: ClockBridgeStatus['pulses']['capabilities'] | undefined, canRequestFlash: boolean) {
  return (key === 'flashlight' && canRequestFlash) || capabilities?.[key] === true;
}

export const defaultClockPulseOptions: ClockPulseOptions = {
  audio: true, vibration: false, flashlight: false, durationMs: 80,
  audioAdvanceMs: 0, vibrationAdvanceMs: 0, flashlightAdvanceMs: 0,
};
export const defaultPulseFields = {
  durationMs: String(defaultClockPulseOptions.durationMs),
  audioAdvanceMs: String(defaultClockPulseOptions.audioAdvanceMs),
  vibrationAdvanceMs: String(defaultClockPulseOptions.vibrationAdvanceMs),
  flashlightAdvanceMs: String(defaultClockPulseOptions.flashlightAdvanceMs),
};
export function pulseOptionsFromFields(selected: Pick<ClockPulseOptions, 'audio' | 'vibration' | 'flashlight'>, fields: typeof defaultPulseFields): ClockPulseOptions {
  const number = (key: keyof typeof fields) => fields[key].trim() ? Number(fields[key]) : defaultClockPulseOptions[key];
  return { audio: selected.audio, vibration: selected.vibration, flashlight: selected.flashlight, durationMs: number('durationMs'),
    audioAdvanceMs: selected.audio ? number('audioAdvanceMs') : defaultClockPulseOptions.audioAdvanceMs,
    vibrationAdvanceMs: selected.vibration ? number('vibrationAdvanceMs') : defaultClockPulseOptions.vibrationAdvanceMs,
    flashlightAdvanceMs: selected.flashlight ? number('flashlightAdvanceMs') : defaultClockPulseOptions.flashlightAdvanceMs };
}
export function validateClockPulseOptions(value: ClockPulseOptions): string | undefined {
  if (!value.audio && !value.vibration && !value.flashlight) return 'Select at least one pulse output.';
  if (!Number.isFinite(value.durationMs) || value.durationMs < 5 || value.durationMs > 100) return 'Pulse duration must be between 5 and 100 ms.';
  for (const key of ['audioAdvanceMs', 'vibrationAdvanceMs', 'flashlightAdvanceMs'] as const) {
    if (!Number.isFinite(value[key]) || Math.abs(value[key]) > 100) return 'Calibration must be between -100 and 100 ms.';
  }
}
export function pulseStartHint(connected: boolean, active: boolean, locked: boolean, direction: ClockBridgeDirection,
  hardwareActive: boolean, options: ClockPulseOptions): string {
  if (!connected) return 'Connect and identify the Time Stick using USB MIDI timing.';
  if (!active) {
    if (direction === 'fromStick' && !hardwareActive) return 'Start PTP on the Time Stick and wait for a reference, then tap Synchronize clocks.';
    if (direction === 'toStick' && hardwareActive) return 'Stop PTP and PPS/serial before using this device as the time reference.';
    return 'Tap Synchronize clocks to start the bridge.';
  }
  if (!locked) return 'Waiting for clock lock. Second pulses stay off until there is a recent, reliable clock mapping.';
  return validateClockPulseOptions(options) ?? 'Clock locked. Select your outputs, then tap Start second pulses.';
}
