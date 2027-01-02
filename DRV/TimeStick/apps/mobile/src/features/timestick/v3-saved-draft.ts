import { parseV3DraftLink, type V3DraftLink } from './v3-draft-link';

export const V3_SAVED_DRAFT_KEY = 'ispcs:timestick:hardware-draft:v1';

/** Store configuration only. A prior interface name or connection is never restored. */
export function encodeSavedV3Draft(value: V3DraftLink): string {
  const d = value.draft;
  const query = { ptpDraft: '1', protocol: value.protocol, localIPv4: d.localIPv4, localMAC: d.localMAC,
    peerIPv4: d.peerIPv4, peerMAC: d.peerMAC, masterClockIdentity: d.masterClockIdentity,
    masterPort: String(d.masterPort), domain: String(d.domain), seconds: String(d.seconds),
    initializeEpoch: String(d.initializeEpoch) };
  parseV3DraftLink(query);
  return JSON.stringify(query);
}

export function decodeSavedV3Draft(text: string): V3DraftLink {
  if (text.length > 2048) throw new Error('Saved hardware settings are too large.');
  const query: unknown = JSON.parse(text);
  if (!query || typeof query !== 'object' || Array.isArray(query)) throw new Error('Invalid saved hardware settings.');
  const value = parseV3DraftLink(query as Parameters<typeof parseV3DraftLink>[0]);
  if (!value) throw new Error('Saved hardware settings have no version.');
  return value;
}
