import { describe, expect, it } from 'vitest';
import { parseV3DraftLink } from '../../src/features/timestick/v3-draft-link';
import { decodeSavedV3Draft, encodeSavedV3Draft } from '../../src/features/timestick/v3-saved-draft';
import { validateHardwareDraft } from '../../src/features/timestick/v3-hardware';

const query = { ptpDraft: '1', protocol: 'v1', localIPv4: '169.254.2.2', localMAC: 'cc:47:92:00:1a:5f',
  peerIPv4: '169.254.1.1', peerMAC: '00:0e:c6:00:40:1a', masterClockIdentity: '000ec6fffe00401a',
  masterPort: '1', domain: '42', seconds: '18', initializeEpoch: 'true' };

describe('saved Time Stick hardware settings', () => {
  it('restores configuration without carrying interface selection or hardware state across launches', () => {
    const profile = parseV3DraftLink(query)!;
    const restored = decodeSavedV3Draft(encodeSavedV3Draft({ ...profile, draft: { ...profile.draft, interfaceName: 'en9' } }));
    expect(restored).toEqual(profile);
    expect(validateHardwareDraft(restored.draft, null)).toEqual(['Select an available Time Stick network interface.']);
    expect(Object.keys(JSON.parse(encodeSavedV3Draft(profile)))).not.toContain('interfaceName');
  });
  it('retains an explicitly selected protocol and epoch option as draft data', () => {
    const profile = parseV3DraftLink({ ...query, protocol: 'v2', initializeEpoch: 'false' })!;
    expect(decodeSavedV3Draft(encodeSavedV3Draft(profile))).toEqual(profile);
  });
  it('rejects stale, corrupt and action-bearing storage values', () => {
    for (const value of ['null', '[]', '{}', '{', 'x'.repeat(2049),
      JSON.stringify({ ...query, start: '1' }), JSON.stringify({ ...query, interfaceName: 'en9' }),
      JSON.stringify({ ...query, localIPv4: '224.0.1.129' }), JSON.stringify({ ...query, protocol: 'v3' }),
      JSON.stringify({ ...query, seconds: 'Infinity' }), JSON.stringify({ ...query, initializeEpoch: true })]) {
      expect(() => decodeSavedV3Draft(value)).toThrow();
    }
  });
  it('refuses to save incomplete settings', () => {
    const profile = parseV3DraftLink(query)!;
    expect(() => encodeSavedV3Draft({ ...profile, draft: { ...profile.draft, peerMAC: '' } })).toThrow();
  });
});
