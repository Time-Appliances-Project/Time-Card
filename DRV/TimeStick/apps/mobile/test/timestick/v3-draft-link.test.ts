import { describe, expect, it } from 'vitest';
import { parseV3DraftLink, requireV3DraftLinkIdle } from '../../src/features/timestick/v3-draft-link';
import { hardwareDraftForInterface, hardwareDraftForSnapshot, validateHardwareDraft } from '../../src/features/timestick/v3-hardware';
import type { NetworkSnapshot } from '../../src/features/timestick/model';

const query = { ptpDraft: '1', protocol: 'v1', localIPv4: '169.254.2.2', localMAC: 'cc:47:92:00:1a:5f',
  peerIPv4: '169.254.1.1', peerMAC: '00:0e:c6:00:40:1a', masterClockIdentity: '000ec6fffe00401a',
  masterPort: '1', domain: '42', seconds: '18', initializeEpoch: 'true' };
const snapshot: NetworkSnapshot = { capturedAt: '', wiredPath: 'available', wiredInterfaces: ['en9'],
  interfaces: [{ name: 'en9', type: 'wired', isUp: true, isRunning: true, addresses: ['169.254.2.2'] }] };

describe('explicit hardware draft links', () => {
  it('decodes the bench URL into a draft without a selected interface or capability', () => {
    const url = new URL(`ispcs://timestick?${new URLSearchParams(query)}`);
    const value = parseV3DraftLink(Object.fromEntries(url.searchParams))!;
    expect(value).toEqual({ protocol: 'v1', draft: { interfaceName: '', localIPv4: '169.254.2.2', localMAC: 'cc:47:92:00:1a:5f',
      peerIPv4: '169.254.1.1', peerMAC: '00:0e:c6:00:40:1a', masterClockIdentity: '000ec6fffe00401a',
      masterPort: 1, domain: 42, seconds: 18, initializeEpoch: true } });
    expect(validateHardwareDraft(value.draft, null)).toEqual(['Select an available Time Stick network interface.']);
  });
  it('requires an explicit version marker and every field without unsafe partial defaults', () => {
    expect(parseV3DraftLink({})).toBeNull(); expect(parseV3DraftLink({ domain: '42' })).toBeNull();
    for (const field of Object.keys(query)) {
      if (field === 'ptpDraft') continue;
      const missing: Record<string, string> = { ...query }; delete missing[field];
      expect(() => parseV3DraftLink(missing), field).toThrow();
    }
    for (const ptpDraft of ['0', '2', '', ['1'], ['1', '1']]) expect(() => parseV3DraftLink({ ...query, ptpDraft })).toThrow();
  });
  it('rejects duplicate values, whitespace, oversized fields and extra action fields', () => {
    for (const field of Object.keys(query)) {
      const value = query[field as keyof typeof query];
      for (const bad of [[value], [value, value], ` ${value}`, `${value}\n`, 'x'.repeat(65)]) {
        expect(() => parseV3DraftLink({ ...query, [field]: bad }), field).toThrow();
      }
    }
    for (const field of ['start', 'identify', 'host', 'interfaceName', 'autoStart', '__proto__']) {
      const candidate = { ...query };
      Object.defineProperty(candidate, field, { value: '1', enumerable: true });
      expect(() => parseV3DraftLink(candidate), field).toThrow();
    }
  });
  it('rejects unusable addresses and identities before applying a draft', () => {
    const changes = [
      { localIPv4: '169.254.254.1' }, { peerIPv4: '224.0.1.129' }, { localIPv4: '127.0.0.1' },
      { peerIPv4: query.localIPv4 }, { localIPv4: '169.254.02.2' }, { peerIPv4: '1.2.3.256' },
      { localMAC: '01:00:5e:00:01:81' }, { localMAC: '00:00:00:00:00:00' }, { peerMAC: query.localMAC },
      { masterClockIdentity: '0000000000000000' }, { masterClockIdentity: '000ec6fffe00401g' },
      { masterClockIdentity: '000ec6fffe00401' }, { protocol: 'legacy' }, { initializeEpoch: '1' },
    ];
    for (const change of changes) expect(() => parseV3DraftLink({ ...query, ...change })).toThrow();
  });
  it('accepts only bounded integers and exact booleans', () => {
    for (const [field, values] of Object.entries({ masterPort: ['0', '65535', '-1', '1.0', '01'],
      domain: ['-1', '128', '4e1', '042'], seconds: ['4', '31', 'Infinity', 'NaN', '18.1'] })) {
      for (const value of values) expect(() => parseV3DraftLink({ ...query, [field]: value })).toThrow();
    }
    expect(parseV3DraftLink({ ...query, protocol: 'v2', domain: '0', seconds: '5', initializeEpoch: 'false',
      localMAC: query.localMAC.toUpperCase(), masterClockIdentity: query.masterClockIdentity.toUpperCase() }))
      .toMatchObject({ protocol: 'v2', draft: { localMAC: query.localMAC, masterClockIdentity: query.masterClockIdentity,
        domain: 0, seconds: 5, initializeEpoch: false } });
    expect(parseV3DraftLink({ ...query, masterPort: '65534', domain: '127', seconds: '30' })).not.toBeNull();
  });
  it('preserves imported addresses through interface choice but still requires actual address membership', () => {
    const draft = parseV3DraftLink(query)!.draft;
    expect(hardwareDraftForSnapshot(draft, null, true)).toBe(draft);
    const automatic = hardwareDraftForSnapshot(draft, snapshot, true);
    expect(automatic).toEqual({ ...draft, interfaceName: 'en9' });
    expect(hardwareDraftForInterface(draft, snapshot, 'en9', true)).toEqual(automatic);
    expect(validateHardwareDraft(automatic, snapshot)).toEqual([]);
    const changed = { ...snapshot, interfaces: [{ ...snapshot.interfaces[0], addresses: ['169.254.9.9'] }] };
    const selected = hardwareDraftForInterface(draft, changed, 'en9', true);
    expect(selected.localIPv4).toBe('169.254.2.2');
    expect(validateHardwareDraft(selected, changed)).toContain('Local IPv4 must belong to the selected interface.');
    expect(hardwareDraftForInterface(draft, snapshot, 'en9')).toMatchObject({ localIPv4: '169.254.2.2', localMAC: '' });
  });
  it('requires idle Hardware mode and refuses existing sessions', () => {
    expect(() => requireV3DraftLinkIdle({ hardwareMode: true, busy: false, hasSession: false })).not.toThrow();
    for (const state of [{ hardwareMode: false, busy: false, hasSession: false },
      { hardwareMode: true, busy: true, hasSession: false }, { hardwareMode: true, busy: false, hasSession: true }]) {
      expect(() => requireV3DraftLinkIdle(state)).toThrow();
    }
  });
});
