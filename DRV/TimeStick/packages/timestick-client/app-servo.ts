import type { MIDITimingRecord } from './types';

export type AppServoKind = 'pi' | 'linreg' | 'kalman' | 'adaptive';
export type AppServoConfig = {
  kind: AppServoKind; kp: number; ki: number; window: number; maxPpb: number; maxStepPpb: number;
  outlierNs: number; measurementNoiseNs: number; processNoisePpb: number; lockThresholdNs: number; lockSamples: number;
};
export type ServoLimits = Pick<AppServoConfig, 'maxPpb' | 'maxStepPpb' | 'outlierNs' | 'lockThresholdNs' | 'lockSamples'>;
export type ServoMeasurement = Readonly<{
  elapsedSeconds: number;
  intervalSeconds: number;
  offsetNanoseconds: number;
  appliedPpb: number;
  effectivePpb: number;
  applicationDelayNs: number;
  exchange: Readonly<MIDITimingRecord>;
}>;
export type ServoAcknowledgment = Readonly<{
  requestedPpb: number;
  acknowledgedPpb: number;
  effectivePpb: number;
  addend: number;
  applicationDelayNs: number;
}>;
export type ServoAlgorithm = {
  propose(measurement: ServoMeasurement): number;
  acknowledge?(correction: ServoAcknowledgment): void;
};
export type CustomServo = Readonly<{
  name: string;
  create: () => ServoAlgorithm;
  limits?: Partial<ServoLimits>;
}>;

export type AppServoStatus = {
  customServoName?: string;
  availability: 'unchecked' | 'unsupported' | 'available'; config: AppServoConfig;
  state: 'idle' | 'waiting' | 'running' | 'stopped' | 'failed'; generation?: number;
  acknowledgedCorrections?: number; correctionPpb?: number; error?: string; withinThreshold?: boolean;
};
export type AppServoRun = { generation: number; config: AppServoConfig; customServoName?: string; recordsLock?: boolean; firstLockSeconds?: number };
export const appServoNames: Record<AppServoKind, string> = { pi: 'PI', linreg: 'Linear regression', kalman: 'Kalman', adaptive: 'Adaptive PI' };
export const defaultAppServo: AppServoConfig = { kind: 'pi', kp: 0.7, ki: 0.1, window: 16, maxPpb: 100000,
  maxStepPpb: 10000, outlierNs: 1000000, measurementNoiseNs: 100, processNoisePpb: 10, lockThresholdNs: 100, lockSamples: 10 };
// Native dictionaries may enumerate identical settings in a different order
// on each status poll. Form identity must depend on values, not property order.
export function appServoConfigKey(value: AppServoConfig): string {
  return JSON.stringify([value.kind, value.kp, value.ki, value.window, value.maxPpb, value.maxStepPpb,
    value.outlierNs, value.measurementNoiseNs, value.processNoisePpb, value.lockThresholdNs, value.lockSamples]);
}
export function validateAppServo(value: unknown): AppServoConfig {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid servo configuration.');
  const v = value as Record<string, unknown>;
  if (Object.keys(v).sort().join() !== Object.keys(defaultAppServo).sort().join() ||
      !['pi', 'linreg', 'kalman', 'adaptive'].includes(v.kind as string)) throw new Error('Select a supported app servo and provide all settings.');
  const ranges = { kp: [0, 10], ki: [0, 10], window: [4, 128], maxPpb: [1, 100000], maxStepPpb: [1, 10000],
    outlierNs: [1, 1000000], measurementNoiseNs: [0.1, 1000000], processNoisePpb: [0.001, 100000], lockThresholdNs: [0.1, 1000000], lockSamples: [1, 1000] };
  for (const [key, [min, max]] of Object.entries(ranges)) {
    if (typeof v[key] !== 'number' || !Number.isFinite(v[key]) || v[key] < min || v[key] > max) throw new Error(`${key} must be between ${min} and ${max}.`);
  }
  const result = v as AppServoConfig;
  for (const key of ['window', 'maxPpb', 'maxStepPpb', 'lockSamples'] as const) if (!Number.isInteger(result[key])) throw new Error(`${key} must be a whole number.`);
  if (result.maxStepPpb > result.maxPpb) throw new Error('The correction step must not exceed the frequency limit.');
  if (result.lockThresholdNs > result.outlierNs) throw new Error('The offset threshold must not exceed the outlier limit.');
  return { ...result };
}
export function customServoConfig(servo: CustomServo) {
  if (typeof servo.name !== 'string' || !servo.name.trim() || servo.name.length > 80 ||
      typeof servo.create !== 'function') throw new Error('Provide a custom servo name and factory.');
  const { maxPpb, maxStepPpb, outlierNs, lockThresholdNs, lockSamples } = { ...defaultAppServo, ...servo.limits };
  return validateAppServo({ ...defaultAppServo, maxPpb, maxStepPpb, outlierNs, lockThresholdNs, lockSamples });
}

export function recordedAppServoRuns(value: unknown): AppServoRun[] {
  if (value === undefined) return [];
  if (!Array.isArray(value) || value.length > 240) throw new Error('Invalid recorded servo configurations.');
  const generations = new Set<number>();
  return value.map(row => {
    if (!row || !Number.isInteger(row.generation) || row.generation < 1 || row.generation > 0xffffffff || generations.has(row.generation)) throw new Error('Invalid recorded servo generation.');
    generations.add(row.generation);
    const firstLockSeconds = row.firstLockSeconds;
    return { generation: row.generation, config: validateAppServo(row.config),
      ...(typeof row.customServoName === 'string' && row.customServoName.length <= 80 ? { customServoName: row.customServoName } : {}),
      ...(row.recordsLock === true ? { recordsLock: true } : {}),
      ...(typeof firstLockSeconds === 'number' && Number.isFinite(firstLockSeconds) && firstLockSeconds >= 0 ? { firstLockSeconds } : {}) };
  });
}
export function recordedServoName(runs: AppServoRun[] | undefined, generation: number | undefined, appControlled = false) {
  const run = runs?.find(run => run.generation === generation);
  return run ? `App ${run.customServoName ?? appServoNames[run.config.kind]}` : appControlled ? 'App servo (configuration unavailable)' : 'Onboard PI';
}
