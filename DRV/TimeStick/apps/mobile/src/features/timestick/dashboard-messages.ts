import { buildHardwareCockpit, buildSimulationCockpit, formatPTPTimestamp, type CockpitExchange } from './cockpit-data';
import type { PlaybackMessage } from './cockpit-motion';
import type { V3RunStatus } from './native';
import type { TimingSample } from './simulation';

const maximumTick = (1n << 64n) - 1n;
const integer = (value: unknown, low: number, high: number): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= low && value <= high;
function tick(value: unknown): bigint | null {
  if (typeof value !== 'string' || !/^(0|[1-9]\d{0,19})$/.test(value)) return null;
  const result = BigInt(value);
  return result <= maximumTick ? result : null;
}

/** Only actual, configuration-matched native events enter hardware playback. */
export function observedMessagePlayback(status: V3RunStatus | null | undefined) {
  const messages: PlaybackMessage[] = [];
  let rejected = 0, otherTraffic = 0;
  const rows = status?.kind === 'packet_diagnostic' ? [] : status?.observedMessages ?? [];
  const dropped = (integer(status?.observedMessagesDropped, 0, Number.MAX_SAFE_INTEGER) ? status.observedMessagesDropped : 0) +
    Math.max(0, rows.length - 512);
  const seen = new Set<string>();
  let previous: bigint | null = null;
  for (const value of rows.slice(-512)) {
    if (value?.matchesRun === false) { otherTraffic++; continue; }
    const time = tick(value?.observedMonotonicNanoseconds);
    const inbound = value?.kind === 'sync' || value?.kind === 'followUp' || value?.kind === 'delayResponse';
    if (!value || value.matchesRun !== true || value.sampleAcceptanceProven !== false ||
        !['sync', 'followUp', 'delayRequest', 'delayResponse'].includes(value.kind) ||
        value.direction !== (inbound ? 'referenceToFollower' : 'followerToReference') ||
        value.clockDomain !== 'host_monotonic_nanoseconds' || value.timeMeaning !== 'event_retrieval_completion' ||
        typeof value.id !== 'string' || !value.id.length || value.id.length > 256 || /[\u0000-\u001f]/.test(value.id) ||
        seen.has(value.id) || time === null || (previous !== null && time < previous) ||
        !integer(value.generation, 1, 0xffffffff) || !integer(value.cookie, 0, 0xffffffff) ||
        !integer(value.sequenceID, 0, 0xffff) || !integer(value.domain, 0, 255) ||
        (value.hardwareTimestamp !== undefined && formatPTPTimestamp(value.hardwareTimestamp) === 'Not recorded') ||
        (value.messageTimestamp !== undefined && formatPTPTimestamp(value.messageTimestamp) === 'Not recorded')) {
      rejected++; continue;
    }
    seen.add(value.id); previous = time;
    messages.push({ id: value.id, kind: value.kind, direction: value.direction,
      observedMonotonicNanoseconds: value.observedMonotonicNanoseconds, clockDomain: value.clockDomain,
      timeMeaning: value.timeMeaning, generation: value.generation, cookie: value.cookie,
      sequenceID: value.sequenceID, hardwareTimestamp: value.hardwareTimestamp, messageTimestamp: value.messageTimestamp });
  }
  return { messages, rejected, otherTraffic, dropped };
}

/** Match identifiers, never attach the latest quartet to an older moving message. */
export function messageExchange(message: PlaybackMessage | null, status: V3RunStatus | null | undefined): CockpitExchange | null {
  if (!message || !status || status.kind === 'packet_diagnostic') return null;
  const matches = status.samples.filter(point => {
    if (point.generation !== message.generation) return false;
    if (message.kind === 'sync') return point.syncSequence === message.sequenceID && message.hardwareTimestamp === point.t2;
    if (message.kind === 'followUp') return point.syncSequence === message.sequenceID && message.messageTimestamp === point.t1;
    if (message.kind === 'delayRequest') return point.delaySequence === message.sequenceID && point.cookie === message.cookie && message.hardwareTimestamp === point.t3;
    return point.delaySequence === message.sequenceID && message.messageTimestamp === point.t4;
  });
  const unique = new Map(matches.map(point => [`${point.generation}:${point.cookie}`, point]));
  if (unique.size !== 1) return null;
  return buildHardwareCockpit({ ...status, samples: [unique.values().next().value!] }).exchange;
}

/** A separate constructed message schedule, never substituted for hardware traffic. */
export function simulationMessagePlayback(samples: readonly TimingSample[]) {
  const messages: PlaybackMessage[] = [];
  const exchanges = new Map<string, CockpitExchange>();
  for (const sample of samples.slice(-128)) {
    const exchange = buildSimulationCockpit(sample, false).exchange;
    if (!exchange || !Number.isSafeInteger(Math.round(sample.seconds * 1e9))) continue;
    const base = BigInt(Math.round(sample.seconds * 1e9));
    const steps = [
      ['sync', 0n], ['followUp', 125_000_000n], ['delayRequest', 400_000_000n], ['delayResponse', 650_000_000n],
    ] as const;
    for (const [kind, delay] of steps) {
      const id = `visual:${sample.seconds}:${kind}`;
      messages.push({ id, kind, direction: kind === 'delayRequest' ? 'followerToReference' : 'referenceToFollower',
        observedMonotonicNanoseconds: String(base + delay), clockDomain: 'simulation_nanoseconds',
        timeMeaning: 'constructed_message_schedule' });
      exchanges.set(id, exchange);
    }
  }
  messages.sort((a, b) => {
    const difference = BigInt(a.observedMonotonicNanoseconds) - BigInt(b.observedMonotonicNanoseconds);
    return difference < 0n ? -1 : difference > 0n ? 1 : 0;
  });
  return { messages, exchanges };
}
