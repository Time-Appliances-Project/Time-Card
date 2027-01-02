import type { V3MeasuredSample, V3RunStatus } from './native';
import type { TimingSample } from './simulation';

export interface CockpitExchange {
  provenance: 'native_completed_exchange' | 'educational_construction';
  generation: number | null;
  syncSequence: number | null;
  delaySequence: number | null;
  cookie: number | null;
  hostMonotonicNanoseconds: string | null;
  relativeSeconds: number;
  offsetNanoseconds: number;
  meanPathDelayNanoseconds: number;
  acknowledgedCorrectionPPB: number | null;
  t1: string;
  t2: string;
  t3: string;
  t4: string;
}

export interface CockpitModel {
  source: 'hardware' | 'simulation';
  running: boolean;
  stage: string;
  runId?: string;
  sampleCount: number;
  rejectedSamples: number;
  exchange: CockpitExchange | null;
  followUp: 'not_exposed' | 'illustrative';
  timestampProvenance: { local: string; reference: string };
  note: string;
  synchronized: false;
}

const uint48Maximum = (1n << 48n) - 1n;
const uint64Maximum = (1n << 64n) - 1n;
const safeIntegerMaximum = BigInt(Number.MAX_SAFE_INTEGER);

function unsigned(text: unknown, maximum: bigint): bigint | null {
  if (typeof text !== 'string' || !/^(0|[1-9]\d{0,19})$/.test(text)) return null;
  const value = BigInt(text);
  return value <= maximum ? value : null;
}

/** ClockTime's exact 48-bit seconds and nine-digit nanoseconds representation. */
function timestamp(value: unknown): value is string {
  if (typeof value !== 'string') return false;
  const match = /^(0|[1-9]\d{0,14})\.(\d{9})$/.exec(value);
  return !!match && unsigned(match[1], uint48Maximum) !== null;
}

/** Never convert an absolute PTP timestamp to a JavaScript Number. */
export function formatPTPTimestamp(value: string | null | undefined): string {
  return timestamp(value) ? value : 'Not recorded';
}

const integer = (value: unknown, min: number, max: number): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max;

function validPoint(point: V3MeasuredSample): boolean {
  return !!point && integer(point.generation, 1, 0xffffffff) && integer(point.cookie, 1, 0xffffffff) &&
    integer(point.syncSequence, 0, 0xffff) && integer(point.delaySequence, 0, 0xffff) &&
    unsigned(point.hostMonotonicNanoseconds, uint64Maximum) !== null &&
    [point.t1, point.t2, point.t3, point.t4].every(timestamp) &&
    Number.isFinite(point.offsetNanoseconds) && Number.isFinite(point.meanPathDelayNanoseconds) &&
    point.meanPathDelayNanoseconds >= 0;
}

/**
 * Presents existing completed-exchange updates. It sends no requests and does
 * not re-estimate offset from the quartet, which lacks PTP correction fields.
 * The quartet alone does not expose Sync.twoStep or Follow_Up receipt metadata.
 * Optional observed-message metadata is handled separately.
 */
export function buildHardwareCockpit(status: V3RunStatus | null | undefined): CockpitModel {
  let origin: bigint | null = null;
  let previous: bigint | null = null;
  let exchange: CockpitExchange | null = null;
  let sampleCount = 0;
  let rejectedSamples = 0;
  const seen = new Set<string>();
  // A packet diagnostic contains no measured timing exchange.
  for (const point of status?.kind === 'packet_diagnostic' ? [] : status?.samples ?? []) {
    if (!validPoint(point)) { rejectedSamples++; continue; }
    const tick = BigInt(point.hostMonotonicNanoseconds);
    const key = `${point.generation}:${point.cookie}`;
    if ((previous !== null && tick <= previous) || seen.has(key) ||
        (origin !== null && tick - origin > safeIntegerMaximum)) {
      rejectedSamples++; continue;
    }
    origin ??= tick;
    previous = tick;
    seen.add(key);
    sampleCount++;
    exchange = {
      provenance: 'native_completed_exchange',
      generation: point.generation, syncSequence: point.syncSequence, delaySequence: point.delaySequence,
      cookie: point.cookie, hostMonotonicNanoseconds: point.hostMonotonicNanoseconds,
      relativeSeconds: Number(tick - origin) / 1e9,
      offsetNanoseconds: point.offsetNanoseconds, meanPathDelayNanoseconds: point.meanPathDelayNanoseconds,
      acknowledgedCorrectionPPB: integer(point.acknowledgedCorrectionPPB, -0x80000000, 0x7fffffff)
        ? point.acknowledgedCorrectionPPB : null,
      t1: point.t1, t2: point.t2, t3: point.t3, t4: point.t4,
    };
  }
  return {
    source: 'hardware', running: status?.running === true, stage: status?.stage ?? 'Waiting for a hardware exchange',
    runId: status?.runId, sampleCount, rejectedSamples, exchange, followUp: 'not_exposed', synchronized: false,
    timestampProvenance: {
      local: 'T2 and T3 are local MAC RX/TX event timestamps reported by the timing service.',
      reference: 'T1 and T4 come from the selected reference messages. Reference hardware timestamping is not independently verified.',
    },
    note: 'Completed quartets alone do not establish Follow_Up presence. Observed message metadata is presented separately. Delay_Resp carries T4; its own send and receive times are not recorded. Arrow positions are schematic, not a shared clock scale.',
  };
}

function decimalTimestamp(nanoseconds: bigint): string {
  return `${nanoseconds / 1_000_000_000n}.${String(nanoseconds % 1_000_000_000n).padStart(9, '0')}`;
}

/** Explicit teaching construction, never a substitute for missing hardware evidence. */
export function buildSimulationCockpit(sample: TimingSample | undefined, running: boolean): CockpitModel {
  const model: CockpitModel = {
    source: 'simulation', running, stage: 'Educational exchange', sampleCount: 0, rejectedSamples: sample ? 1 : 0,
    exchange: null, followUp: 'illustrative', synchronized: false,
    timestampProvenance: { local: 'Synthetic local clock values.', reference: 'Synthetic reference clock values.' },
    note: 'Educational construction from rounded simulation offset and delay, with an arbitrary epoch and 1 ms turnaround. No packets, protocol sequence IDs, hardware timestamps or service acknowledgements were observed.',
  };
  if (!sample?.accepted || !sample.reference || sample.offsetNs === null || sample.pathDelayNs === null ||
      !Number.isFinite(sample.seconds) || sample.seconds < 0 || !Number.isFinite(sample.offsetNs) ||
      !Number.isFinite(sample.pathDelayNs) || sample.pathDelayNs < 0) return model;
  const offset = Math.round(sample.offsetNs), delay = Math.round(sample.pathDelayNs);
  const elapsed = Math.round(sample.seconds * 1e9);
  if (![offset, delay, elapsed].every(Number.isSafeInteger)) return model;
  const phase = BigInt(offset), path = BigInt(delay);
  const t1 = 1_000_000_000_000_000n + BigInt(elapsed) + (phase < 0n ? -phase : phase);
  const t2 = t1 + path + phase;
  const t3 = t2 + 1_000_000n;
  const t4 = t3 + path - phase;
  model.exchange = {
    provenance: 'educational_construction', generation: null, syncSequence: null, delaySequence: null,
    cookie: null, hostMonotonicNanoseconds: null, relativeSeconds: sample.seconds,
    offsetNanoseconds: offset, meanPathDelayNanoseconds: delay, acknowledgedCorrectionPPB: null,
    t1: decimalTimestamp(t1), t2: decimalTimestamp(t2), t3: decimalTimestamp(t3), t4: decimalTimestamp(t4),
  };
  model.sampleCount = 1;
  model.rejectedSamples = 0;
  return model;
}
