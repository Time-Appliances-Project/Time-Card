import { describe, expect, it } from 'vitest';
import { defaultHardwareDraft, V3_PACKET_CHECKS, hardwareDraftForSnapshot, interfaceChoiceLabel, isUnicastIPv4, isUnicastMAC, selectedInterfaceDefaults,
  v3Capabilities, v3Interfaces, v3Telemetry, validateHardwareDraft, type V3MeasuredSample } from '../../src/features/timestick/v3-hardware';
import type { NetworkSnapshot } from '../../src/features/timestick/model';

const snapshot: NetworkSnapshot = { capturedAt: '', wiredPath: 'unsatisfied', wiredInterfaces: [], interfaces: [
  { name: 'en9', isUp: true, isRunning: true, addresses: ['169.254.9.84', 'fe80::1'] },
  { name: 'lo0', isUp: true, isRunning: true, addresses: ['127.0.0.1'] },
] };
const draft = { ...defaultHardwareDraft(), interfaceName: 'en9', localIPv4: '169.254.9.84',
  localMAC: '00:0e:c6:00:1a:53', peerIPv4: '169.254.1.1', peerMAC: '00:0e:c6:00:1a:5f',
  masterClockIdentity: '0011223344556677' };
const point = (time: string, cookie: number, extra: Partial<V3MeasuredSample> = {}): V3MeasuredSample => ({
  hostMonotonicNanoseconds: time, generation: 1, syncSequence: cookie, delaySequence: cookie,
  cookie, offsetNanoseconds: 42, meanPathDelayNanoseconds: 100, ...extra,
});

describe('Time Stick hardware controls', () => {
  it('keeps the short packet check and offers a bounded 60-sequence extended fixture', () => {
    expect(V3_PACKET_CHECKS.short).toEqual({ packetCount: 10, durationSeconds: 60 });
    expect(V3_PACKET_CHECKS.extended).toEqual({ packetCount: 60, durationSeconds: 120 });
  });
  it('keeps TSV3 capabilities separate from legacy PPS bits', () => {
    expect(v3Capabilities(9)).toMatchObject({ clockRead: true, receiveTimestamps: true, frequencyAdjust: false, follower: false, ppsOutput: false });
    expect(v3Capabilities(4)).toMatchObject({ frequencyAdjust: true, ppsOutput: false });
    expect(v3Capabilities(31)).toMatchObject({ follower: true, ppsOutput: false, ppsInput: false, gnss: false, grandmaster: false });
    for (const value of [undefined, -1, 32, 1.5, NaN]) expect(v3Capabilities(value).follower).toBe(false);
  });
  it('permits explicit unclassified Ethernet choices without guessing hardware identity', () => {
    expect(v3Interfaces(snapshot).map((i) => i.name)).toEqual(['en9']);
    const knownWifi: NetworkSnapshot = { ...snapshot, interfaces: [{ ...snapshot.interfaces[0], type: 'wifi' }] };
    expect(v3Interfaces(knownWifi)).toEqual([]);
    expect(selectedInterfaceDefaults(snapshot, 'en9')).toEqual({ localIPv4: '169.254.9.84', localMAC: '' });
    const ambiguous = { ...snapshot, interfaces: [{ ...snapshot.interfaces[0], addresses: ['169.254.9.84', '192.168.1.2'] }] };
    expect(selectedInterfaceDefaults(ambiguous, 'en9').localIPv4).toBe('');
  });
  it('offers the observed VPN-era en9 address without auto-selecting or claiming wired identity', () => {
    const observed: NetworkSnapshot = { ...snapshot, wiredPath: 'unavailable', wiredPathReason: 'notAvailable', interfaces: [
      { name: 'en9', type: 'unclassified', isUp: true, isRunning: true, addresses: ['169.254.215.0'] },
      { name: 'en0', type: 'wifi', isUp: true, isRunning: true, addresses: ['172.16.200.40'] },
      { name: 'utun4', type: 'vpn', isUp: true, isRunning: true, addresses: ['10.0.0.1'] },
      { name: 'ipsec0', isUp: true, isRunning: true, addresses: ['10.0.0.2'] },
      { name: 'en10', isUp: true, isRunning: false, addresses: ['169.254.215.1'] },
    ] };
    expect(v3Interfaces(observed).map((i) => i.name)).toEqual(['en9']);
    expect(interfaceChoiceLabel(observed.interfaces[0])).toContain('unclassified, select explicitly');
    expect(selectedInterfaceDefaults(observed, 'en9').localIPv4).toBe('169.254.215.0');
    expect(hardwareDraftForSnapshot(defaultHardwareDraft(), observed).interfaceName).toBe('');
    expect(validateHardwareDraft({ ...draft, localIPv4: '169.254.215.0' }, observed)).toEqual([]);
    const classified: NetworkSnapshot = { ...observed, interfaces: [{ ...observed.interfaces[0], type: 'wired' }] };
    expect(hardwareDraftForSnapshot(defaultHardwareDraft(), classified).interfaceName).toBe('en9');
  });
  it('derives a unique wired default without overriding user edits', () => {
    const known = { ...snapshot, wiredInterfaces: ['en9'] };
    expect(interfaceChoiceLabel(v3Interfaces(known)[0])).toContain('OS-classified wired');
    expect(hardwareDraftForSnapshot(defaultHardwareDraft(), known).localIPv4).toBe('169.254.9.84');
    expect(hardwareDraftForSnapshot(defaultHardwareDraft(), snapshot).interfaceName).toBe('');
    expect(hardwareDraftForSnapshot(draft, known)).toBe(draft);
  });
  it('requires current local address membership and an explicit distinct master', () => {
    expect(validateHardwareDraft(draft, snapshot)).toEqual([]);
    expect(validateHardwareDraft({ ...draft, localIPv4: '169.254.9.85' }, snapshot)).toContain('Local IPv4 must belong to the selected interface.');
    expect(validateHardwareDraft({ ...draft, peerIPv4: draft.localIPv4, peerMAC: draft.localMAC }, snapshot)).toHaveLength(2);
    expect(validateHardwareDraft({ ...draft, masterPort: 65535 }, snapshot)).toContain('Master port must be 1 to 65534.');
    expect(validateHardwareDraft({ ...draft, masterClockIdentity: '0000000000000000' }, snapshot).length).toBeGreaterThan(0);
    for (const seconds of [4, 31, NaN]) expect(validateHardwareDraft({ ...draft, seconds }, snapshot).length).toBeGreaterThan(0);
  });
  it('refuses malformed, multicast, loopback and service addresses', () => {
    for (const ip of ['1.2.3.256', '01.2.3.4', '127.0.0.1', '0.0.0.0', '224.0.1.129', '169.254.254.1', '::1']) expect(isUnicastIPv4(ip)).toBe(false);
    for (const mac of ['00:00:00:00:00:00', '01:00:5e:00:01:81', 'ff:ff:ff:ff:ff:ff', '1234']) expect(isUnicastMAC(mac)).toBe(false);
  });
  it('plots relative monotonic nanoseconds without losing integer precision or inventing corrections', () => {
    const samples = v3Telemetry([point('9007199254740993000', 1), point('9007199254740993001', 2, { acknowledgedCorrectionPPB: -23 })]);
    expect(samples[1].seconds).toBe(0.000000001);
    expect(samples.map((s) => s.correctionPpb)).toEqual([null, -23]);
    expect(samples.every((s) => s.state === 'acquiring')).toBe(true);
  });
  it('rejects duplicates, backwards time, malformed timestamps and invalid measurements', () => {
    const samples = v3Telemetry([point('100', 1), point('101', 1), point('99', 2), point('102', 2),
      point('18446744073709551616', 3), point('103', 3, { offsetNanoseconds: NaN }),
      point('104', 4, { meanPathDelayNanoseconds: -1 }), point('105', 5, { acknowledgedCorrectionPPB: NaN })]);
    expect(samples).toHaveLength(3);
    expect(samples[2].correctionPpb).toBeNull();
  });
});
