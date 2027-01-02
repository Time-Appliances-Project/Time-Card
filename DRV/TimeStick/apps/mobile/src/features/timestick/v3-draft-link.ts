import { defaultHardwareDraft, isUnicastIPv4, isUnicastMAC, type V3HardwareDraft } from './v3-hardware';
import type { V3ServiceProtocol } from './v3-lifecycle';

export interface V3DraftLink {
  protocol: V3ServiceProtocol;
  draft: V3HardwareDraft;
}

type Query = Record<string, string | string[] | undefined>;
const fields = ['ptpDraft', 'protocol', 'localIPv4', 'localMAC', 'peerIPv4', 'peerMAC',
  'masterClockIdentity', 'masterPort', 'domain', 'seconds', 'initializeEpoch'] as const;

/** Untrusted URL data prepares a draft only. Interface membership is checked at Start. */
export function parseV3DraftLink(query: Query): V3DraftLink | null {
  if (query.ptpDraft === undefined) return null;
  if (Object.keys(query).some((key) => !fields.includes(key as typeof fields[number]))) {
    throw new Error('The hardware draft link contains an unsupported field.');
  }
  const text = (key: typeof fields[number]) => {
    const value = query[key];
    if (typeof value !== 'string' || !value || value.length > 64 || value.trim() !== value) {
      throw new Error(`The hardware draft link has a missing, repeated or invalid ${key}.`);
    }
    return value;
  };
  if (text('ptpDraft') !== '1') throw new Error('Unsupported hardware draft link version.');
  const protocol = text('protocol');
  if (protocol !== 'v1' && protocol !== 'v2') throw new Error('Choose v1 or v2 in the hardware draft link.');
  const integer = (key: 'masterPort' | 'domain' | 'seconds', min: number, max: number) => {
    const value = text(key);
    if (!/^(0|[1-9]\d*)$/.test(value) || !Number.isSafeInteger(Number(value)) || Number(value) < min || Number(value) > max) {
      throw new Error(`The hardware draft link has an invalid ${key}.`);
    }
    return Number(value);
  };
  const localIPv4 = text('localIPv4'), peerIPv4 = text('peerIPv4');
  const localMAC = text('localMAC').toLowerCase(), peerMAC = text('peerMAC').toLowerCase();
  const masterClockIdentity = text('masterClockIdentity').toLowerCase();
  const initializeEpoch = text('initializeEpoch');
  if (!isUnicastIPv4(localIPv4) || !isUnicastIPv4(peerIPv4) || localIPv4 === peerIPv4) {
    throw new Error('The hardware draft link requires distinct unicast IPv4 addresses.');
  }
  if (!isUnicastMAC(localMAC) || !isUnicastMAC(peerMAC) || localMAC === peerMAC) {
    throw new Error('The hardware draft link requires distinct unicast Ethernet MAC addresses.');
  }
  if (!/^[\da-f]{16}$/.test(masterClockIdentity) || /^0+$/.test(masterClockIdentity)) {
    throw new Error('The hardware draft link requires a nonzero 16-character master clock identity.');
  }
  if (initializeEpoch !== 'true' && initializeEpoch !== 'false') {
    throw new Error('The hardware draft link requires initializeEpoch=true or false.');
  }
  return { protocol, draft: { ...defaultHardwareDraft(), localIPv4, localMAC, peerIPv4, peerMAC,
    masterClockIdentity, masterPort: integer('masterPort', 1, 65534), domain: integer('domain', 0, 127),
    seconds: integer('seconds', 5, 30), initializeEpoch: initializeEpoch === 'true' } };
}

export function requireV3DraftLinkIdle(state: { hardwareMode: boolean; busy: boolean; hasSession: boolean }) {
  if (!state.hardwareMode || state.busy || state.hasSession) {
    throw new Error('Apply a hardware draft only in Hardware mode before identifying a service or starting a run.');
  }
}
