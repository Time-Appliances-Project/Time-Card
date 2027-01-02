import { describe, expect, it } from 'vitest';
import { midiSession } from '../../src/features/timestick/midi-session';
import type { MIDITimingStatus } from '../../src/features/timestick/native';
const idle = (): MIDITimingStatus => ({ connected: true, receiving: true, frames: 10, records: [], commandsSupported: true,
  commandPortAvailable: true, controlAgeSeconds: 0.1, control: { sequence: 1, operation: 1, result: 0, phase: 0, error: 0,
    generation: 0, remainingSeconds: 0, nominalAndBuffersRestored: true, armed: false, profile: 'PI', domain: 42, maximumDurationSeconds: 60 } });
describe('USB timing session readiness', () => {
  it('keeps Start available for valid configured domains including zero', () => {
    for (const domain of [0, 1, 42, 255]) {
      expect(midiSession({ ...idle(), control: { ...idle().control!, domain } }).ready).toBe(true);
    }
    for (const domain of [-1, 256, 0.5, NaN]) {
      expect(midiSession({ ...idle(), control: { ...idle().control!, domain } }).ready).toBe(false);
    }
  });
  it('keeps the selected policy independent of the elected role on firmware 74', () => {
    const base = idle();
    const state: MIDITimingStatus = { ...base, automaticRoleSupported: true, selectedRole: 'automatic', mayOwnActiveRun: true,
      control: { ...base.control!, armed: true, dualRoleSupported: true, hardwareGrandmasterSupported: true, supportedRoles: ['follower', 'grandmaster'] } };
    for (const [electedRole, label] of [['listening', 'Listening'], ['grandmaster', 'Grandmaster'], ['follower', 'Follower']] as const) {
      expect(midiSession({ ...state, electedRole })).toMatchObject({ selectedRole: 'automatic', label: `Automatic: ${label}` });
    }
    expect(midiSession({ ...state, automaticRoleSupported: false }).selectedRole).toBe('follower');
  });
  it('restores PTP controls after confirmed host-clock cleanup on a dual-role stick', () => {
    const status: MIDITimingStatus = { ...idle(), selectedRole: 'grandmaster', control: { ...idle().control!,
      profile: 'HostClock', phase: 9, operation: 3, dualRoleSupported: true,
      hardwareGrandmasterSupported: true, supportedRoles: ['follower', 'grandmaster'] } };
    expect(midiSession(status)).toMatchObject({ ready: true, active: false, canSelectRole: true,
      label: 'Ready for hardware grandmaster' });
    for (const change of [{ armed: true }, { nominalAndBuffersRestored: false }, { error: 99 },
      { dualRoleSupported: false }, { supportedRoles: ['grandmaster'] as ('grandmaster' | 'follower')[] }]) {
      expect(midiSession({ ...status, control: { ...status.control!, ...change } }).ready).toBe(false);
    }
  });
  it('replaces the old Start message after an acknowledged automatic stop', () => {
    for (const operation of [2, 4]) {
      const stopped = { ...idle(), control: { ...idle().control!, operation, phase: 9, generation: 27 } };
      expect(midiSession(stopped)).toMatchObject({ ready: true, active: false });
      expect(midiSession(stopped).stoppedMessage).toContain('PTP has stopped.');
    }
  });
  it('reports an app-servo watchdog stop carried by its last correction acknowledgment', () => {
    const stopped = { ...idle(), control: { ...idle().control!, profile: 'AppServo', operation: 7, phase: 9, generation: 27 } };
    expect(midiSession(stopped)).toMatchObject({ ready: true, active: false });
    expect(midiSession(stopped).stoppedMessage).toContain('PTP has stopped.');
    expect(midiSession({ ...stopped, controlAgeSeconds: 3 }).stoppedMessage).toBeNull();
    expect(midiSession({ ...stopped, control: { ...stopped.control, nominalAndBuffersRestored: false } }).stoppedMessage).toBeNull();
  });
  it('labels idle readiness with the selected role and active timing with the actual role', () => {
    const selected = { ...idle(), selectedRole: 'follower' as const, control: { ...idle().control!, profile: 'HardwareGM',
      dualRoleSupported: true, hardwareGrandmasterSupported: true, supportedRoles: ['follower', 'grandmaster'] as ('follower' | 'grandmaster')[] } };
    expect(midiSession(selected)).toMatchObject({ label: 'Ready for PTP', grandmaster: true });
    expect(midiSession({ ...selected, control: { ...selected.control, armed: true, phase: 2, nominalAndBuffersRestored: false } }).label).toBe('Hardware grandmaster running');
  });
  it('does not present an active follower with no completed exchange as synchronized', () => {
    const base = idle();
    const running = { ...base, control: { ...base.control!, armed: true, phase: 2, generation: 3 } };
    expect(midiSession(running).label).toBe('PTP follower awaiting exchange');
    const stamp = { seconds: '1', nanoseconds: 1000 };
    const exchange = { sequence: 1, domain: 42, kind: 'exchange' as const, mac: 'cc:47:92:00:30:75', flags: 31, hardwareTimestampClaims: true,
      generation: 3, syncSequence: 1, delaySequence: 2, t1: stamp, t2: stamp, t3: stamp, t4: stamp,
      relativeSeconds: 1, offsetNanoseconds: 10, meanPathDelayNanoseconds: 100, acknowledgedCorrectionPPB: 0 };
    expect(midiSession({ ...running, exchanges: [exchange], lastMeasurementAgeSeconds: 0.1 }).label)
      .toBe('PTP follower receiving exchanges');
    expect(midiSession({ ...running, exchanges: [exchange], lastMeasurementAgeSeconds: 3 }).label)
      .toBe('PTP follower receiving exchanges');
    expect(midiSession({ ...running, exchanges: [exchange], lastMeasurementAgeSeconds: 12 }).label)
      .toBe('PTP follower awaiting exchange');
  });
  it('never describes stale status or uncertain cleanup as an acknowledged stop', () => {
    const stopped = { ...idle(), control: { ...idle().control!, operation: 4, phase: 9 } };
    for (const change of [{ connected: false }, { controlAgeSeconds: 3 }, { mayOwnActiveRun: true }, { shutdownError: 'Unknown' }])
      expect(midiSession({ ...stopped, ...change }).stoppedMessage).toBeNull();
    for (const change of [{ armed: true }, { error: 2 }, { result: 5 }, { nominalAndBuffersRestored: false }, { operation: 3 }, { operation: 1 }])
      expect(midiSession({ ...stopped, control: { ...stopped.control, ...change } }).stoppedMessage).toBeNull();
  });
  it('explains link timeout and cleanup faults without granting Start permission', () => {
    for (const error of [2, 91, 92, 94, 99]) {
      const status = { ...idle(), control: { ...idle().control!, phase: 9, error } };
      expect(midiSession(status)).toMatchObject({ ready: false, canStop: true, unsettled: true });
      expect(midiSession(status).recoveryMessage).toContain(error === 2 ? 'Ethernet link' : 'Hardware cleanup');
      expect(midiSession({ ...status, connected: false }).recoveryMessage).toBeNull();
    }
    expect(midiSession(idle()).recoveryMessage).toBeNull();
  });
  it('identifies follower error 41 as a local TX timestamp failure, not a missing reply', () => {
    const failed = { ...idle(), control: { ...idle().control!, phase: 9, error: 41 } };
    expect(midiSession(failed)).toMatchObject({ ready: false, canStop: true });
    expect(midiSession(failed).recoveryMessage).toContain('own Delay_Req transmit timestamp');
    expect(midiSession(failed).recoveryMessage).toContain('does not mean a PTP reply timed out');
  });
  it('requires fresh acknowledged idle hardware before Start', () => {
    expect(midiSession(idle()).ready).toBe(true);
    expect(midiSession(null).ready).toBe(false);
    for (const change of [{ receiving: false }, { connected: false }, { controlAgeSeconds: 3 }, { controlAgeSeconds: -1 },
      { commandsSupported: false }, { shutdownError: 'Stop unknown' }, { mayOwnActiveRun: true }]) {
      expect(midiSession({ ...idle(), ...change }).ready).toBe(false);
    }
  });
  it('does not turn rejected Identify, failed cleanup or an unsupported profile into Start permission', () => {
    for (const change of [{ result: 3 }, { error: 1 }, { nominalAndBuffersRestored: false }, { profile: 'Unknown' }, { domain: 256 }]) {
      expect(midiSession({ ...idle(), control: { ...idle().control!, ...change } }).ready).toBe(false);
    }
  });
  it('keeps Stop available while running or after a lost Start acknowledgment', () => {
    const running = { ...idle(), mayOwnActiveRun: true, control: { ...idle().control!, armed: true, remainingSeconds: 25 } };
    expect(midiSession(running)).toMatchObject({ ready: false, active: true, canStop: true, unsettled: true });
    const uncertain = { ...idle(), control: undefined, commandsSupported: false, mayOwnActiveRun: true };
    expect(midiSession(uncertain)).toMatchObject({ ready: false, canStop: true, unsettled: true });
  });
  it('offers continuous operation only after explicit negotiation and a matching capability', () => {
    const capable = { ...idle(), control: { ...idle().control!, continuousSupported: true, leaseSeconds: 15 } };
    expect(midiSession(capable)).toMatchObject({ continuous: false, ready: true });
    const negotiated = { ...capable, continuousNegotiated: true };
    expect(midiSession(negotiated)).toMatchObject({ continuous: true, ready: true });
    for (const change of [{ continuousSupported: false }, { leaseSeconds: 60 }, { leaseSeconds: undefined }]) {
      expect(midiSession({ ...negotiated, control: { ...negotiated.control, ...change } })).toMatchObject({ continuous: false, ready: false });
    }
  });
  it('distinguishes a continuous run from a finite run on capable firmware', () => {
    const running = { ...idle(), continuousNegotiated: true, mayOwnActiveRun: true,
      control: { ...idle().control!, armed: true, nominalAndBuffersRestored: false, continuousSupported: true, leaseSeconds: 15 } };
    expect(midiSession(running)).toMatchObject({ active: true, runningContinuously: false, ready: false });
    expect(midiSession({ ...running, continuousRun: true })).toMatchObject({ active: true, runningContinuously: true, canStop: true });
    expect(midiSession({ ...running, continuousRun: true, receiving: false }).runningContinuously).toBe(false);
  });
  it('offers idle role selection only after explicit dual-role capability', () => {
    const dual = { ...idle(), selectedRole: 'grandmaster' as const,
      control: { ...idle().control!, dualRoleSupported: true, hardwareGrandmasterSupported: true, supportedRoles: ['follower', 'grandmaster'] as ('follower' | 'grandmaster')[] } };
    expect(midiSession(dual)).toMatchObject({ dualRole: true, selectedRole: 'grandmaster', grandmaster: false, canSelectRole: true });
    expect(midiSession({ ...dual, mayOwnActiveRun: true }).canSelectRole).toBe(false);
    expect(midiSession({ ...dual, commandBusy: true }).canSelectRole).toBe(false);
    expect(midiSession({ ...dual, controlAgeSeconds: 3 }).canSelectRole).toBe(false);
    expect(midiSession(idle()).dualRole).toBe(false);
    for (const change of [{ dualRoleSupported: false }, { supportedRoles: ['grandmaster'] as const }, { hardwareGrandmasterSupported: false }]) {
      expect(midiSession({ ...dual, control: { ...dual.control, ...change, supportedRoles: [...(change.supportedRoles ?? dual.control.supportedRoles)] } }).canSelectRole).toBe(false);
    }
  });

});
