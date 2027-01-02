import { expect, it, vi } from 'vitest';
import { readTimingControls } from '../../src/features/timestick/timing-controls';
import type { NativeTimeStick, MIDITimingStatus } from '../../src/features/timestick/native';

it('discovers new domain-zero support after firmware installation without setting a domain or starting PTP', async () => {
  const calls: string[] = [];
  let status = { control: { domain: 0, armed: false }, domainSupported: false } as MIDITimingStatus;
  const native = {
    midiCommand: async (op: number) => { calls.push(`command:${op}`); return status.control; },
    midiStatus: async () => status,
    midiRate: async (value: number) => { calls.push(`rate:${value}`); return status; },
    midiDomain: async (value: number) => { calls.push(`domain:${value}`); return status = { ...status, domainSupported: true }; },
    midiConfigureServo: async () => { calls.push('servo-query'); return status; },
  } as unknown as NativeTimeStick;
  const result = await readTimingControls(native);
  expect(calls).toEqual(['command:1', 'rate:0', 'domain:256', 'servo-query']);
  expect(result.domainSupported).toBe(true); expect(result.control?.domain).toBe(0);
});
it('only identifies an active run and does not change its controls', async () => {
  const query = vi.fn();
  const native = { midiCommand: async () => ({}), midiStatus: async () => ({ control: { armed: true } }),
    midiRate: query, midiDomain: query, midiConfigureServo: query } as unknown as NativeTimeStick;
  await readTimingControls(native); expect(query).not.toHaveBeenCalled();
});
