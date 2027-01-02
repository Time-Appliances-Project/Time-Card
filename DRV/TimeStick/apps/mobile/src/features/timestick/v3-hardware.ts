import type { InterfaceInfo, NetworkSnapshot } from './model';
import type { TelemetrySample } from '../../../../../packages/timing-lab/telemetry';

export const V3_PACKET_CHECKS = {
  short: { packetCount: 10, durationSeconds: 60 },
  extended: { packetCount: 60, durationSeconds: 120 },
} as const;

export const V3_ENDPOINT = '169.254.254.1:50801';
export const V3_FIXED_SERVO = { kp: 0.7, ki: 0.1, maximumPpb: 100_000, maximumStepPpb: 10_000 } as const;

export interface V3HardwareDraft {
  interfaceName: string;
  localIPv4: string;
  localMAC: string;
  peerIPv4: string;
  peerMAC: string;
  masterClockIdentity: string;
  masterPort: number;
  domain: number;
  seconds: number;
  initializeEpoch: boolean;
}

export const defaultHardwareDraft = (): V3HardwareDraft => ({
  interfaceName: '', localIPv4: '', localMAC: '', peerIPv4: '', peerMAC: '',
  masterClockIdentity: '', masterPort: 1, domain: 0, seconds: 30, initializeEpoch: true,
});

export function isUnicastIPv4(value: string) {
  const parts = value.split('.');
  if (parts.length !== 4 || parts.some((p) => !/^(0|[1-9]\d{0,2})$/.test(p) || Number(p) > 255)) return false;
  const first = Number(parts[0]);
  return first > 0 && first !== 127 && first < 224 && value !== '169.254.254.1';
}

export function isUnicastMAC(value: string) {
  return /^(?:[\da-f]{2}:){5}[\da-f]{2}$/i.test(value) && value !== '00:00:00:00:00:00' &&
    (parseInt(value.slice(0, 2), 16) & 1) === 0;
}

export function ipv4Addresses(item: InterfaceInfo) {
  return item.addresses.filter(isUnicastIPv4);
}

/** Enumeration is a choice list, never a TimeStick identity assertion. */
export function v3Interfaces(snapshot: NetworkSnapshot | null) {
  return snapshot?.interfaces.filter((i) => i.isUp && i.isRunning && !/^(lo|utun|ipsec|ppp|pdp_ip|awdl|llw)/.test(i.name) &&
    !['wifi', 'cellular', 'loopback', 'vpn'].includes(i.type ?? '')).map((item): InterfaceInfo => ({
      ...item, type: item.type ?? (snapshot.wiredInterfaces.includes(item.name) ? 'wired' : 'unclassified'),
    })) ?? [];
}

export function interfaceChoiceLabel(item: InterfaceInfo) {
  const classification = item.type === 'wired' ? 'OS-classified wired' : 'unclassified, select explicitly';
  return `${item.name} · ${ipv4Addresses(item).join(', ') || 'waiting for IPv4'} · ${classification}`;
}

export function selectedInterfaceDefaults(snapshot: NetworkSnapshot | null, name: string) {
  const item = snapshot?.interfaces.find((i) => i.name === name);
  const ips = item ? ipv4Addresses(item) : [];
  const mac = (item as (InterfaceInfo & { macAddress?: string }) | undefined)?.macAddress;
  return { localIPv4: ips.length === 1 ? ips[0] : '', localMAC: mac && isUnicastMAC(mac) ? mac.toLowerCase() : '' };
}

/** Keep explicitly imported addresses until the user asks to replace them. */
export function hardwareDraftForInterface(draft: V3HardwareDraft, snapshot: NetworkSnapshot | null,
  interfaceName: string, preserveDraftAddresses = false): V3HardwareDraft {
  return { ...draft, interfaceName, ...(preserveDraftAddresses ? {} : selectedInterfaceDefaults(snapshot, interfaceName)) };
}

/** Auto-select only one system-classified wired interface, until the user edits the form. */
export function hardwareDraftForSnapshot(draft: V3HardwareDraft, snapshot: NetworkSnapshot | null,
  preserveDraftAddresses = false): V3HardwareDraft {
  if (draft.interfaceName || !snapshot) return draft;
  const eligible = v3Interfaces(snapshot);
  const wired = eligible.filter((item) => ipv4Addresses(item).length &&
    (item.type === 'wired' || snapshot.wiredInterfaces.includes(item.name))).map((item) => item.name);
  if (wired.length !== 1) return draft;
  return hardwareDraftForInterface(draft, snapshot, wired[0], preserveDraftAddresses);
}

export function validateHardwareDraft(draft: V3HardwareDraft, snapshot: NetworkSnapshot | null): string[] {
  const errors: string[] = [];
  const item = v3Interfaces(snapshot).find((i) => i.name === draft.interfaceName);
  if (!item || !item.isUp) errors.push('Select an available Time Stick network interface.');
  if (!isUnicastIPv4(draft.localIPv4)) errors.push('Enter the local unicast IPv4 address.');
  else if (item && !item.addresses.includes(draft.localIPv4)) errors.push('Local IPv4 must belong to the selected interface.');
  if (!isUnicastIPv4(draft.peerIPv4)) errors.push('Enter the master’s unicast IPv4 address.');
  if (draft.localIPv4 && draft.localIPv4 === draft.peerIPv4) errors.push('Local and master IPv4 addresses must differ.');
  if (!isUnicastMAC(draft.localMAC)) errors.push('Enter the actual local Time Stick MAC address.');
  if (!isUnicastMAC(draft.peerMAC)) errors.push('Enter the master’s Ethernet MAC address.');
  if (draft.localMAC && draft.localMAC.toLowerCase() === draft.peerMAC.toLowerCase()) errors.push('Local and master MAC addresses must differ.');
  if (!/^[\da-f]{16}$/i.test(draft.masterClockIdentity) || /^0+$/.test(draft.masterClockIdentity)) {
    errors.push('Enter the master clock identity as 16 hexadecimal characters.');
  }
  if (!Number.isInteger(draft.masterPort) || draft.masterPort < 1 || draft.masterPort > 65534) errors.push('Master port must be 1 to 65534.');
  if (!Number.isInteger(draft.domain) || draft.domain < 0 || draft.domain > 127) errors.push('PTP domain must be 0 to 127.');
  if (!Number.isInteger(draft.seconds) || draft.seconds < 5 || draft.seconds > 30) errors.push('Run duration must be 5 to 30 seconds.');
  return errors;
}

/** TSV3 bits are unrelated to the older TSTK capability bits. */
export function v3Capabilities(bits: number | undefined) {
  const valid = Number.isInteger(bits) && bits! >= 0 && bits! <= 31;
  const has = (mask: number) => valid && (bits! & mask) === mask;
  return { clockRead: has(1), clockSet: has(2), frequencyAdjust: has(4), receiveTimestamps: has(8),
    transmitTimestamps: has(16), follower: has(31), ppsInput: false, ppsOutput: false,
    gnss: false, grandmaster: false };
}

export interface V3MeasuredSample {
  hostMonotonicNanoseconds: string;
  generation: number;
  syncSequence: number;
  delaySequence: number;
  cookie: number;
  offsetNanoseconds: number;
  meanPathDelayNanoseconds: number;
  acknowledgedCorrectionPPB?: number | null;
}

/** Only relative monotonic differences cross into Number. No lock is inferred. */
export function v3Telemetry(points: readonly V3MeasuredSample[]): TelemetrySample[] {
  const valid = points.filter((p) => /^\d{1,20}$/.test(p.hostMonotonicNanoseconds) && BigInt(p.hostMonotonicNanoseconds) <= 18446744073709551615n &&
    Number.isFinite(p.offsetNanoseconds) && Number.isFinite(p.meanPathDelayNanoseconds) &&
    p.meanPathDelayNanoseconds >= 0);
  if (!valid.length) return [];
  const origin = BigInt(valid[0].hostMonotonicNanoseconds);
  let previous = -1n;
  const seen = new Set<string>();
  return valid.flatMap((point) => {
    const tick = BigInt(point.hostMonotonicNanoseconds);
    const key = `${point.generation}:${point.cookie}:${point.syncSequence}:${point.delaySequence}`;
    if (tick <= previous || tick < origin || tick - origin > BigInt(Number.MAX_SAFE_INTEGER) || seen.has(key)) return [];
    previous = tick; seen.add(key);
    return [{ seconds: Number(tick - origin) / 1e9, offsetNs: point.offsetNanoseconds,
      pathDelayNs: point.meanPathDelayNanoseconds,
      correctionPpb: point.acknowledgedCorrectionPPB != null && Number.isFinite(point.acknowledgedCorrectionPPB)
        ? point.acknowledgedCorrectionPPB : null,
      accepted: true, state: 'acquiring' as const }];
  }).slice(-600);
}
