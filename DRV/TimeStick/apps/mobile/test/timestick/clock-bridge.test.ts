import { describe, expect, it } from 'vitest';
import { defaultClockPulseOptions as defaults, defaultPulseFields, pulseOptionsFromFields, pulseOutputSelectable, pulseStartHint, validateClockPulseOptions } from '../../src/features/timestick/clock-bridge';
import { ptpProgress } from '../../src/features/timestick/ptp-progress';
import type { MIDITimingStatus } from '../../src/features/timestick/native';

describe('clock pulse settings', () => {
  it('lets Android request camera permission and retry a negative flashlight probe', () => {
    const caps = { audio: true, vibration: false, flashlight: false };
    expect(pulseOutputSelectable('flashlight', undefined, true)).toBe(true);
    expect(pulseOutputSelectable('flashlight', caps, true)).toBe(true);
    expect(pulseOutputSelectable('flashlight', caps, false)).toBe(false);
    expect(pulseOutputSelectable('vibration', caps, true)).toBe(false);
    expect(pulseOutputSelectable('audio', caps, true)).toBe(true);
  });
  it('starts each output with the preset and restores a cleared field without losing explicit zero', () => {
    const selected = { audio: true, vibration: true, flashlight: true };
    expect(defaultPulseFields).toEqual({ durationMs: '80', audioAdvanceMs: '0', vibrationAdvanceMs: '0', flashlightAdvanceMs: '0' });
    expect(pulseOptionsFromFields(selected, defaultPulseFields)).toEqual({ ...defaults, ...selected });
    expect(pulseOptionsFromFields(selected, { ...defaultPulseFields, durationMs: '', vibrationAdvanceMs: '-12' })).toMatchObject({ durationMs: 80, vibrationAdvanceMs: -12 });
    expect(validateClockPulseOptions(pulseOptionsFromFields(selected, { ...defaultPulseFields, durationMs: '0' }))).toBeDefined();
    expect(pulseOptionsFromFields({ ...selected, audio: false }, { ...defaultPulseFields, audioAdvanceMs: '-' }).audioAdvanceMs).toBe(0);
  });
  it('explains the next action for each bridge direction and while waiting for lock', () => {
    expect(pulseStartHint(false, false, false, 'fromStick', false, defaults)).toContain('Connect');
    expect(pulseStartHint(true, false, false, 'fromStick', false, defaults)).toContain('Start PTP');
    expect(pulseStartHint(true, false, false, 'toStick', true, defaults)).toContain('Stop PTP');
    expect(pulseStartHint(true, false, false, 'toStick', false, defaults)).toContain('Synchronize clocks');
    expect(pulseStartHint(true, true, false, 'fromStick', true, defaults)).toContain('Waiting');
    expect(pulseStartHint(true, true, true, 'fromStick', true, defaults)).toContain('Start second pulses');
  });
  it('requires a selected output and finite bounded calibration', () => {
    expect(validateClockPulseOptions(defaults)).toBeUndefined();
    expect(validateClockPulseOptions({ ...defaults, audio: false })).toBeDefined();
    for (const durationMs of [NaN, Infinity, 0, 101]) expect(validateClockPulseOptions({ ...defaults, durationMs })).toBeDefined();
    for (const audioAdvanceMs of [NaN, Infinity, -101, 101]) expect(validateClockPulseOptions({ ...defaults, audioAdvanceMs })).toBeDefined();
  });
  it('identifies host clock activity without claiming Ethernet PTP progress', () => {
    const status = { controlEvents: [{ sequence: 1, generation: 1, operation: 2, result: 0, error: 0,
      profile: 'HostClock', armed: true, phase: 2 }], samples: [] } as unknown as MIDITimingStatus;
    const text = ptpProgress(status).join('\n');
    expect(text).toContain('Clock bridge running');
    expect(text).not.toContain('receiving PTP');
  });
});
