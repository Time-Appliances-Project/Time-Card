import { appServoNames, customServoConfig, defaultAppServo, validateAppServo, type AppServoConfig, type CustomServo } from '../../../packages/timestick-client/app-servo';
import { TimeStickClient } from '../../../packages/timestick-client/client';
import type { GNSSCommand, MIDIRoleSelection, MIDITimingStatus } from '../../../packages/timestick-client/types';
import { MidiPort, type MidiDevices } from './midi-port';

export type RunOptions = { role: MIDIRoleSelection; domain?: number; rate?: number; servo: AppServoConfig | CustomServo | 'onboard' };
export const servoNames = { ...appServoNames, onboard: 'On-device PI' };
export const roles = ['follower', 'grandmaster', 'automatic'] as const;
export const servoFields = {
  kp: 'Phase gain (1/s)', ki: 'Integral gain (1/s²)', window: 'Regression window (samples)',
  maxPpb: 'Frequency limit (ppb)', maxStepPpb: 'Correction limit (ppb per exchange)',
  outlierNs: 'Outlier limit (ns)', measurementNoiseNs: 'Measurement noise (ns)',
  processNoisePpb: 'Frequency process noise (ppb/√s)', lockThresholdNs: 'Lock threshold (ns)', lockSamples: 'Consecutive samples within threshold',
} satisfies Record<Exclude<keyof AppServoConfig, 'kind'>, string>;

export function servoConfig(kind: string, settings: unknown = {}): AppServoConfig | 'onboard' {
  if (!settings || typeof settings !== 'object' || Array.isArray(settings)) throw new Error('Servo settings must be a JSON object.');
  if (kind === 'onboard') {
    if (Object.keys(settings).length) throw new Error('On-device PI uses the firmware settings.');
    return kind;
  }
  if ('kind' in settings && settings.kind !== kind) throw new Error('The config file kind must match the selected servo.');
  return validateAppServo({ ...defaultAppServo, ...settings, kind });
}

export function validateRun(options: RunOptions) {
  if (!roles.includes(options.role)) throw new Error('Choose follower, grandmaster or automatic.');
  if (options.domain !== undefined && (!Number.isInteger(options.domain) || options.domain < 0 || options.domain > 255)) throw new Error('PTP domain must be a whole number from 0 to 255.');
  if (options.rate !== undefined && ![1, 2, 4].includes(options.rate)) throw new Error('Exchange rate must be 1, 2 or 4 per second.');
  if (options.role !== 'follower' && options.servo !== 'onboard') throw new Error('Host servos require the explicit follower role.');
  if (options.servo !== 'onboard' && 'create' in options.servo) customServoConfig(options.servo);
}

export function controller(devices: MidiDevices, { allowPPSOutput = false } = {}) {
  const midi = new MidiPort(devices, allowPPSOutput);
  const client = new TimeStickClient(midi.port, undefined, { automaticRole: true, sharedIO: true });
  return { midi, client };
}

export async function connect(client: TimeStickClient, id: number) {
  await client.connect(id);
  try {
    await client.command(1);
  } catch (error) {
    await client.disconnect();
    throw error;
  }
}

export async function start(client: TimeStickClient, options: RunOptions, signal?: AbortSignal) {
  validateRun(options);
  signal?.throwIfAborted();
  // Identify also verifies the firmware state before configuration.
  await client.command(1);
  if (options.role === 'automatic' && !client.status().automaticRoleSupported) await client.firmwareInfo();
  await client.selectRole(options.role);
  if (options.domain !== undefined && options.domain !== client.status().control?.domain) {
    await client.domain(256);
    await client.domain(options.domain);
  }
  if (options.rate !== undefined && options.rate !== client.status().exchangeRateHz) await client.rate(options.rate);
  if (options.servo === 'onboard') client.useOnboardServo();
  else if ('create' in options.servo) await client.configureCustomServo(options.servo);
  else await client.configureServo(options.servo);
  signal?.throwIfAborted();
  await client.command(2);
}

export type PPSOptions = Required<Pick<GNSSCommand, 'connector' | 'polarity'>>;
export type PPSMode = NonNullable<GNSSCommand['mode']>;

export async function applyPPS(client: TimeStickClient, mode: PPSMode, options: PPSOptions) {
  const status = client.status();
  if (mode !== 'off' && (!status.control?.armed || status.control.phase !== 2 || status.control.error)) {
    throw new Error('Start PTP and wait for the hardware clock before applying PPS.');
  }
  const io = status.gnss?.sharedControls ? status.gnss : await client.gnssCommand({ operation: 'identify' });
  if (!io.sharedControls) throw new Error('PPS requires firmware with shared I/O support.');
  return client.gnssCommand({ operation: 'pps', mode, ...options });
}

export function snapshot(status: MIDITimingStatus) {
  const control = status.control;
  const row = status.exchanges?.at(-1);
  const activeSample = row?.generation === control?.generation ? row : undefined;
  const gm = status.grandmaster?.latest;
  const activeGM = gm?.generation === control?.generation ? gm : undefined;
  const error = status.shutdownError || status.renewalError || status.appServo?.error ||
    (control?.error ? `Device error ${control.error}` : undefined);
  const role = status.electedRole ?? status.selectedRole;
  const restored = !!control?.nominalAndBuffersRestored && !control.armed && !control.error &&
    [0, 9].includes(control.phase) && !status.mayOwnActiveRun && !status.shutdownError;
  return {
    state: error && !restored ? 'error' : !status.connected ? 'disconnected' : !status.receiving ? 'telemetry stale' :
      !control ? 'waiting for controls' : !control.armed ? 'idle' : control.phase !== 2 ? 'waiting for link' :
        role === 'listening' ? 'listening for grandmaster' : role === 'grandmaster' ? 'grandmaster running' :
          activeSample && (status.lastMeasurementAgeSeconds ?? Infinity) < 3 ? 'receiving exchanges' : 'waiting for exchanges',
    error, role, domain: control?.domain, frames: status.frames, exchanges: status.uniqueExchanges ?? 0,
    offsetNs: activeSample?.offsetNanoseconds, delayNs: activeSample?.meanPathDelayNanoseconds,
    correctionPpb: status.appServo?.correctionPpb ?? activeSample?.acknowledgedCorrectionPPB,
    inThreshold: status.appServo?.withinThreshold, acknowledgedCorrections: status.appServo?.acknowledgedCorrections,
    syncTimestamps: activeGM?.syncTimestampCount, delayResponses: activeGM?.delayResponseDMACompletions,
    restored,
  };
}
