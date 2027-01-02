import { describe, expect, it } from 'vitest';
import { ncmInterfaces, ncmLocalAddress, validateNCMOptions } from '../../src/features/timestick/ncm-connection';
import { midiSession } from '../../src/features/timestick/midi-session';
import type { NetworkSnapshot } from '../../src/features/timestick/model';
import type { MIDITimingStatus } from '../../src/features/timestick/native';

const snapshot = (): NetworkSnapshot => ({ capturedAt: new Date().toISOString(), wiredPath: 'unavailable', wiredInterfaces: [],
  interfaces: [
    { name: 'en15', type: 'wired', isUp: true, isRunning: true, addresses: ['169.254.9.89', 'fe80::1'] },
    { name: 'en16', type: 'unclassified', isUp: true, isRunning: true, addresses: ['169.254.2.2'] },
    { name: 'en0', type: 'wifi', isUp: true, isRunning: true, addresses: ['169.254.3.3'] },
    { name: 'utun1', type: 'vpn', isUp: true, isRunning: true, addresses: ['169.254.4.4'] },
    { name: 'en20', type: 'wired', isUp: true, isRunning: false, addresses: ['169.254.5.5'] },
  ] });
const options = () => ({ interfaceName: 'en15', localIPv4: '169.254.9.89', deviceMAC: 'cc:47:92:00:0f:52' });
describe('Ethernet timing selection', () => {
  it('lists local wired candidates independently of default internet reachability, with unverified links labeled', () => {
    expect(ncmInterfaces(snapshot())).toEqual([
      { name: 'en15', verifiedWired: true, addresses: ['169.254.9.89'] },
      { name: 'en16', verifiedWired: false, addresses: ['169.254.2.2'] },
    ]);
  });
  it('requires the exact current source address and physical unicast MAC', () => {
    expect(validateNCMOptions({ ...options(), deviceMAC: ' CC:47:92:00:0F:52 ' }, snapshot())).toEqual(options());
    for (const edit of [{ interfaceName: 'en0' }, { interfaceName: 'en20' }, { localIPv4: '169.254.2.2' },
      { deviceMAC: 'ff:ff:ff:ff:ff:ff' }, { deviceMAC: '00:00:00:00:00:00' }, { deviceMAC: 'cc4792000f52' }]) {
      expect(() => validateNCMOptions({ ...options(), ...edit }, snapshot())).toThrow();
    }
    const changed = snapshot(); changed.interfaces[0].addresses = ['169.254.9.90'];
    expect(() => validateNCMOptions(options(), changed)).toThrow();
  });
  it('does not accept management address, malformed IPv4 or another subnet as a source', () => {
    for (const address of ['169.254.100.1', '169.254.0.0', '169.254.255.255', '169.254.300.1', '169.254.01.1',
      '169.254.2.2/16', '192.168.1.2', '::1', '169.254.2.2\n']) expect(ncmLocalAddress(address)).toBe(false);
  });
  it('reuses dashboard readiness without treating armed phase0 as synchronization', () => {
    const value: MIDITimingStatus = { connected: true, receiving: true, frames: 0, records: [], commandsSupported: true,
      commandPortAvailable: true, controlAgeSeconds: 0, continuousNegotiated: true, continuousRun: true, mayOwnActiveRun: true,
      control: { sequence: 2, operation: 2, result: 0, phase: 0, error: 0, generation: 1, remainingSeconds: 15,
        nominalAndBuffersRestored: false, armed: true, profile: 'PI', domain: 42, maximumDurationSeconds: 60,
        continuousSupported: true, leaseSeconds: 15 } };
    expect(midiSession(value)).toMatchObject({ active: true, ready: false, canStop: true, label: 'Starting PTP follower' });
    expect(midiSession({ ...value, receiving: false })).toMatchObject({ ready: false, unsettled: true, canStop: true });
  });
});
