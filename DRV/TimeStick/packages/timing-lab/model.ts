export const models = {
  'timestick-v3': { name: 'Time Stick', chip: 'AX88279A' },
} as const;

export type ServoKind = 'pi' | 'linreg' | 'kalman' | 'adaptive';
export type Role = 'follower' | 'grandmaster' | 'auto';
export type Capability = 'clockRead' | 'frequencyAdjust' | 'ppsOutput' | 'ppsInput' | 'gnss' | 'ptpFollower' | 'ptpGrandmaster';
export const capabilityNames: Record<Capability, string> = {
  clockRead: 'Hardware clock', frequencyAdjust: 'Frequency adjustment', ppsOutput: 'PPS output',
  ppsInput: 'PPS input capture', gnss: 'GNSS receiver', ptpFollower: 'PTP follower', ptpGrandmaster: 'PTP grandmaster',
};

export interface TimeStickConfig {
  version: 1;
  name: string;
  model: keyof typeof models;
  ptp: {
    role: Role; transport: 'UDPv4' | 'UDPv6' | 'L2'; delayMechanism: 'E2E' | 'P2P';
    domain: number; priority1: number; priority2: number; logSyncInterval: number;
    logAnnounceInterval: number; announceReceiptTimeout: number; twoStep: boolean;
    delayAsymmetryNs: number;
  };
  servo: {
    kind: ServoKind; kp: number; ki: number; window: number; maxPpb: number;
    lockThresholdNs: number; lockSamples: number; outlierNs: number;
    measurementNoiseNs: number; processNoisePpb: number; holdoverSeconds: number;
  };
  pps: {
    inputEnabled: boolean; inputEdge: 'rising' | 'falling'; inputCableDelayNs: number;
    outputEnabled: boolean; outputPolarity: 'positive' | 'negative';
    pulseWidthNs: number; phaseNs: number; allowHoldover: boolean;
  };
  gnss: {
    enabled: boolean; protocol: 'NMEA' | 'UBX'; baud: number;
    constellations: ('GPS' | 'Galileo' | 'GLONASS' | 'BeiDou')[];
    reference: 'gnss' | 'pps' | 'free-running';
  };
  simulation: { initialOffsetNs: number; oscillatorPpb: number; pathDelayNs: number; jitterNs: number; seed: number };
}

export function defaultConfig(): TimeStickConfig {
  return {
    version: 1, name: 'My Time Stick', model: 'timestick-v3',
    ptp: { role: 'follower', transport: 'UDPv4', delayMechanism: 'E2E', domain: 0,
      priority1: 128, priority2: 128, logSyncInterval: 0, logAnnounceInterval: 1,
      announceReceiptTimeout: 3, twoStep: true, delayAsymmetryNs: 0 },
    servo: { kind: 'pi', kp: 0.5, ki: 0.08, window: 16, maxPpb: 100_000,
      lockThresholdNs: 500, lockSamples: 8, outlierNs: 100_000_000,
      measurementNoiseNs: 100, processNoisePpb: 1, holdoverSeconds: 30 },
    pps: { inputEnabled: false, inputEdge: 'rising', inputCableDelayNs: 0,
      outputEnabled: false, outputPolarity: 'positive', pulseWidthNs: 10_000_000, phaseNs: 0, allowHoldover: false },
    gnss: { enabled: true, protocol: 'NMEA', baud: 9600, constellations: ['GPS', 'Galileo'], reference: 'gnss' },
    simulation: { initialOffsetNs: 20_000, oscillatorPpb: 250, pathDelayNs: 50_000, jitterNs: 100, seed: 1588 },
  };
}

// Imported profiles are untrusted data. Reject malformed values before they reach a controller.
export function validateConfig(input: unknown): string[] {
  const errors: string[] = [];
  const object = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);
  if (!object(input)) return ['Profile must be a JSON object.'];
  const c = input;
  const choice = (v: unknown, choices: readonly unknown[], label: string) => { if (!choices.includes(v)) errors.push(`${label}: choose a supported value.`); };
  const number = (v: unknown, min: number, max: number, label: string, integer = false) => {
    if (typeof v !== 'number' || !Number.isFinite(v) || v < min || v > max || (integer && !Number.isInteger(v))) {
      errors.push(`${label}: enter ${integer ? 'an integer' : 'a number'} from ${min} to ${max}.`);
    }
  };
  const bool = (v: unknown, label: string) => { if (typeof v !== 'boolean') errors.push(`${label}: expected true or false.`); };
  if (c.version !== 1) errors.push('Unsupported profile version.');
  if (typeof c.name !== 'string' || !c.name.trim() || c.name.length > 80) errors.push('Profile name: use 1 to 80 characters.');
  choice(c.model, Object.keys(models), 'Device family');
  for (const key of ['ptp', 'servo', 'pps', 'gnss', 'simulation']) if (!object(c[key])) errors.push(`Missing ${key} settings.`);
  if (errors.length) return errors;
  const p = c.ptp as Record<string, unknown>, s = c.servo as Record<string, unknown>;
  const pp = c.pps as Record<string, unknown>, g = c.gnss as Record<string, unknown>, sim = c.simulation as Record<string, unknown>;
  choice(p.role, ['follower', 'grandmaster', 'auto'], 'PTP role');
  choice(p.transport, ['UDPv4', 'UDPv6', 'L2'], 'Transport');
  choice(p.delayMechanism, ['E2E', 'P2P'], 'Delay mechanism');
  number(p.domain, 0, 127, 'Domain', true);
  for (const key of ['priority1', 'priority2']) number(p[key], 0, 255, key, true);
  number(p.logSyncInterval, -4, 4, 'Log Sync interval', true);
  number(p.logAnnounceInterval, -3, 4, 'Log Announce interval', true);
  number(p.announceReceiptTimeout, 2, 10, 'Announce receipt timeout', true);
  number(p.delayAsymmetryNs, -1e9, 1e9, 'Delay asymmetry'); bool(p.twoStep, 'Two-step');
  choice(s.kind, ['pi', 'linreg', 'kalman', 'adaptive'], 'Servo');
  number(s.kp, 0.001, 1, 'Proportional gain'); number(s.ki, 0, 1, 'Integral gain');
  number(s.window, 4, 128, 'Regression window', true); number(s.maxPpb, 1, 1e8, 'Frequency limit');
  number(s.lockThresholdNs, 1, 1e9, 'Lock threshold'); number(s.lockSamples, 2, 100, 'Lock samples', true);
  number(s.outlierNs, 1, 1e10, 'Outlier limit'); number(s.measurementNoiseNs, 0.1, 1e8, 'Measurement noise');
  number(s.processNoisePpb, 0.001, 1e6, 'Process noise'); number(s.holdoverSeconds, 0, 3600, 'Holdover limit');
  if ((s.outlierNs as number) < (s.lockThresholdNs as number)) errors.push('Outlier limit must be at least the lock threshold.');
  bool(pp.inputEnabled, 'PPS input'); bool(pp.outputEnabled, 'PPS output'); bool(pp.allowHoldover, 'PPS in holdover');
  choice(pp.inputEdge, ['rising', 'falling'], 'Input edge'); choice(pp.outputPolarity, ['positive', 'negative'], 'Output polarity');
  number(pp.inputCableDelayNs, -1e9, 1e9, 'Input cable delay'); number(pp.pulseWidthNs, 1, 999_999_999, 'Pulse width', true);
  number(pp.phaseNs, -999_999_999, 999_999_999, 'PPS phase', true);
  bool(g.enabled, 'GNSS enabled'); choice(g.protocol, ['NMEA', 'UBX'], 'Receiver protocol');
  choice(g.baud, [9600, 19200, 38400, 57600, 115200], 'Serial baud');
  choice(g.reference, ['gnss', 'pps', 'free-running'], 'Time reference');
  if (!Array.isArray(g.constellations) || !g.constellations.length || new Set(g.constellations).size !== g.constellations.length ||
      g.constellations.some((v) => !['GPS', 'Galileo', 'GLONASS', 'BeiDou'].includes(String(v)))) errors.push('Select at least one supported constellation, without duplicates.');
  number(sim.initialOffsetNs, -1e9, 1e9, 'Initial offset'); number(sim.oscillatorPpb, -1e6, 1e6, 'Oscillator error');
  number(sim.pathDelayNs, 0, 1e9, 'Path delay'); number(sim.jitterNs, 0, 1e8, 'Jitter'); number(sim.seed, 1, 0xffffffff, 'Seed', true);
  return errors;
}

export function parseProfile(text: string): TimeStickConfig {
  if (text.length > 32_768) throw new Error('Profile exceeds 32 KB.');
  let data: unknown;
  try { data = JSON.parse(text); } catch { throw new Error('Profile is not valid JSON.'); }
  const errors = validateConfig(data);
  if (errors.length) throw new Error(errors.join('\n'));
  // Copy only known fields. Unknown imported keys are never persisted or exported.
  const base = defaultConfig(), value = data as TimeStickConfig;
  base.name = value.name.trim(); base.model = value.model;
  for (const section of ['ptp', 'servo', 'pps', 'gnss', 'simulation'] as const) {
    for (const key of Object.keys(base[section])) {
      (base[section] as unknown as Record<string, unknown>)[key] = (value[section] as unknown as Record<string, unknown>)[key];
    }
  }
  return JSON.parse(JSON.stringify(base)) as TimeStickConfig;
}

export interface InterfaceInfo {
  name: string; isUp: boolean; isRunning: boolean; addresses: string[];
  type?: 'wired' | 'wifi' | 'cellular' | 'loopback' | 'vpn' | 'unclassified';
}
export interface NetworkSnapshot {
  capturedAt: string; wiredPath: string; wiredInterfaces: string[]; interfaces: InterfaceInfo[];
  wiredPathReason?: string;
  ipv4CandidateInterfaces?: string[];
  wiredPathScope?: string;
}
export interface BridgeInfo {
  model: number; name: string; chip: string; simulated: boolean; capabilities: number; maximumPpb: number; generation: number;
  transport?: { wired: boolean; wifi: boolean; localEndpoint: string; remoteEndpoint: string; availableInterfaces: string[] };
}

export function bridgeCapabilities(info: BridgeInfo | null): Record<Capability, boolean> {
  // The current proposed bridge has no PPS-input/GNSS API or PTP state machine.
  return { clockRead: !!info && !!(info.capabilities & 1), frequencyAdjust: !!info && !!(info.capabilities & 2),
    ppsOutput: !!info && !!(info.capabilities & 4), ppsInput: false, gnss: false, ptpFollower: false, ptpGrandmaster: false };
}

export function diagnosticSummary(snapshot: NetworkSnapshot | null, baseline: string[] | null): string {
  if (!snapshot) return 'Native interface diagnostics require an Apple build with the Time Stick module.';
  if (snapshot.wiredPath === 'unavailable' && snapshot.wiredPathReason === 'localNetworkDenied') {
    return 'iOS reports local network access denied for ISPCS. Enable Local Network for ISPCS in Settings, then retry the service connection.';
  }
  const added = baseline === null ? [] : snapshot.interfaces.filter((v) => !baseline.includes(v.name));
  if (added.some((v) => !v.addresses.length)) return 'A new interface has no IP address. USB enumeration alone does not establish a timing connection.';
  if (snapshot.wiredPath === 'available') return 'The OS reports an available wired path. Device identity and timing capabilities still require a service handshake.';
  if (snapshot.wiredPath === 'checking') return 'Checking the passive wired path status. A service connection tests endpoint reachability separately.';
  const candidates = snapshot.interfaces.filter((item) => item.isUp && item.isRunning &&
    !/^(lo|utun|ipsec|ppp|pdp_ip|awdl|llw)/.test(item.name) &&
    !['wifi', 'cellular', 'loopback', 'vpn'].includes(item.type ?? '') && item.addresses.some((address) => {
      const parts = address.split('.');
      return parts.length === 4 && parts.every((part) => /^(0|[1-9]\d{0,2})$/.test(part) && Number(part) <= 255) &&
        Number(parts[0]) > 0 && Number(parts[0]) !== 127 && Number(parts[0]) < 224 && address !== '169.254.254.1';
    }));
  if (candidates.length) return `Active IPv4 candidates: ${candidates.map((item) => item.name).join(', ')}. The OS wired-path result does not determine whether these interfaces are reachable. Match the address in Settings > Ethernet and select the interface explicitly; VPN or routing policy can affect path classification.`;
  return 'The passive monitor has not reported an available wired path. This does not determine whether a local Ethernet endpoint is reachable. Compare interface addresses and test the documented service endpoint.';
}
