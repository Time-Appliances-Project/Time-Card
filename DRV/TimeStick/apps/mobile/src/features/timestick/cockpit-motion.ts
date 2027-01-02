export type MotionSource = 'hardware' | 'simulation';
export type MotionMessage = 'sync' | 'followUp' | 'delayRequest' | 'delayResponse';
export interface PlaybackMessage {
  id: string;
  kind: MotionMessage;
  direction: 'referenceToFollower' | 'followerToReference';
  observedMonotonicNanoseconds: string;
  clockDomain: 'host_monotonic_nanoseconds' | 'simulation_nanoseconds';
  timeMeaning: 'event_retrieval_completion' | 'constructed_message_schedule';
  generation?: number | null;
  cookie?: number | null;
  sequenceID?: number | null;
  hardwareTimestamp?: string | null;
  messageTimestamp?: string | null;
}
export interface PlaybackSummary { queued: number; skipped: number; playing: boolean }
export interface PlaybackInput {
  messages: readonly PlaybackMessage[];
  source: MotionSource;
  identityKey: string;
  animate: boolean;
  replayToken?: number | string;
  phase: number | null;
  reducedMotion: boolean;
  foreground: boolean;
  playbackRate: number;
}
export interface PlaybackClock {
  now: () => number;
  after: (callback: () => void, milliseconds: number) => unknown;
  cancel: (handle: unknown) => void;
}
export interface PlaybackCallbacks {
  start: (message: PlaybackMessage, duration: number, serial: number) => void;
  finish: (serial: number) => void;
  clear: () => void;
  event: (message: PlaybackMessage | null) => void;
  summary: (summary: PlaybackSummary) => void;
}
interface Entry { message: PlaybackMessage; observed: bigint; due: number; duration: number; serial: number }
const rates = [0.1, 0.25, 0.5, 1];
export const PLAYBACK_LIMITS = { pending: 512, active: 32, lagMilliseconds: 30_000 } as const;
export const playbackRateOrDefault = (rate: number) => rates.includes(rate) ? rate : 0.25;

/** Keep local retrieval timestamps as integers until subtracting a bounded interval. */
function readBatch(messages: readonly PlaybackMessage[], source: MotionSource) {
  const result: { message: PlaybackMessage; observed: bigint }[] = [];
  let previous = -1n;
  const ids = new Set<string>();
  for (const message of messages) {
    const validKind = ['sync', 'followUp', 'delayRequest', 'delayResponse'].includes(message.kind);
    if (!validKind || !message.id || message.id.length > 256 ||
      message.direction !== (message.kind === 'delayRequest' ? 'followerToReference' : 'referenceToFollower') ||
      message.clockDomain !== (source === 'hardware' ? 'host_monotonic_nanoseconds' : 'simulation_nanoseconds') ||
      message.timeMeaning !== (source === 'hardware' ? 'event_retrieval_completion' : 'constructed_message_schedule') ||
      !/^(0|[1-9]\d{0,19})$/.test(message.observedMonotonicNanoseconds)) return null;
    const observed = BigInt(message.observedMonotonicNanoseconds);
    if (observed > 0xffffffffffffffffn || observed < previous || ids.has(message.id)) return null;
    previous = observed; ids.add(message.id); result.push({ message, observed });
  }
  return result;
}

/**
 * Finite, bounded playback of supplied observations only. Message onset spacing
 * follows the one declared clock domain / rate. The particle's flight duration
 * is visual, not a measured transit interval. No quartet-derived fallback.
 */
export class MessagePlayback {
  private scope: string | null = null;
  private rate = 0.25;
  private autoAllowed = false;
  private token?: number | string;
  private mode: 'automatic' | 'replay' | null = null;
  private seen = new Set<string>();
  private highWater = -1n;
  private pending: Entry[] = [];
  private active: Entry[] = [];
  private epoch: { observed: bigint; wall: number } | null = null;
  private serial = 0;
  private timer: unknown = null;
  private skipped = 0;
  private lastEvent: string | null = null;
  private lastSummary = '';
  private disposed = false;
  constructor(private clock: PlaybackClock, private callbacks: PlaybackCallbacks) {}

  update(input: PlaybackInput) {
    if (this.disposed) return;
    const scope = JSON.stringify([input.source, input.identityKey]);
    const rate = playbackRateOrDefault(input.playbackRate);
    const permitted = input.phase === null && !input.reducedMotion && input.foreground;
    const autoAllowed = permitted && input.animate;
    const changedScope = this.scope !== scope;
    const initialOrResumed = changedScope || rate !== this.rate || (autoAllowed && !this.autoAllowed);
    const explicitReplay = !changedScope && input.replayToken !== undefined && input.replayToken !== this.token;
    if (changedScope) { this.seen.clear(); this.highWater = -1n; this.skipped = 0; }
    const batch = readBatch(input.messages, input.source);
    const fresh = batch?.filter(({ message, observed }) => !this.seen.has(message.id) &&
      (input.source === 'simulation' || observed >= this.highWater)) ?? [];
    if (batch) for (const { message, observed } of batch) {
      this.seen.add(message.id); if (observed > this.highWater) this.highWater = observed;
    }
    // Native status retains at most512 events; bound dedup history as well.
    while (this.seen.size > 2048) this.seen.delete(this.seen.values().next().value!);
    this.scope = scope; this.token = input.replayToken; this.rate = rate; this.autoAllowed = autoAllowed;
    if (!batch || !permitted) { this.stop(); this.emit(); return; }
    if (explicitReplay) {
      this.stop(); this.mode = 'replay'; this.append(batch, input.source); return;
    }
    if (initialOrResumed || (!input.animate && this.mode === 'automatic')) { this.stop(); this.emit(); return; }
    if (input.animate && fresh.length) {
      // Do not mix a frozen replay with incoming live observations.
      if (this.mode === 'replay') this.stop();
      this.mode = 'automatic'; this.append(fresh, input.source);
    } else this.emit();
  }

  private append(batch: { message: PlaybackMessage; observed: bigint }[], source: MotionSource) {
    if (!batch.length) { this.emit(); return; }
    const now = this.clock.now();
    if (!this.epoch) this.epoch = { observed: batch[0].observed, wall: now };
    for (const { message, observed } of batch) {
      const interval = Number(observed - this.epoch.observed) / 1_000_000 / this.rate;
      this.pending.push({ message, observed, due: this.epoch.wall + interval,
        duration: 400 / this.rate, serial: ++this.serial });
    }
    // A new simulated sample may add earlier events than a previous sample's
    // future constructed response. Hardware observations retain their order.
    if (source === 'simulation') this.pending.sort((a, b) =>
      a.observed < b.observed ? -1 : a.observed > b.observed ? 1 : a.serial - b.serial);
    // Slow viewing must not build an unbounded stale history. Rebase a retained
    // contiguous suffix after visible flights, preserving its internal spacing.
    let drop = Math.max(0, this.pending.length - PLAYBACK_LIMITS.pending);
    const newest = this.pending[this.pending.length - 1];
    while (drop < this.pending.length - 1 &&
      (newest.due - this.pending[drop].due > PLAYBACK_LIMITS.lagMilliseconds ||
       newest.due - now > PLAYBACK_LIMITS.lagMilliseconds)) {
      drop++;
      if (newest.due - now > PLAYBACK_LIMITS.lagMilliseconds &&
        newest.due - this.pending[drop].due <= PLAYBACK_LIMITS.lagMilliseconds) break;
    }
    if (drop) {
      this.skipped += drop; this.pending.splice(0, drop);
      const resumeAt = Math.max(now, ...this.active.map((entry) => entry.due + entry.duration));
      const first = this.pending[0]; this.epoch = { observed: first.observed, wall: resumeAt };
      for (const entry of this.pending) entry.due = resumeAt + Number(entry.observed - first.observed) / 1_000_000 / this.rate;
    }
    if (this.pending.length === 1 && this.pending[0].due - now > PLAYBACK_LIMITS.lagMilliseconds) {
      this.skipped++; this.pending = []; this.epoch = null;
    }
    this.drain();
  }

  private drain = () => {
    if (this.disposed) return;
    if (this.timer !== null) { this.clock.cancel(this.timer); this.timer = null; }
    const now = this.clock.now();
    const finished = this.active.filter((entry) => entry.due + entry.duration <= now);
    this.active = this.active.filter((entry) => entry.due + entry.duration > now);
    for (const entry of finished) this.callbacks.finish(entry.serial);
    while (this.pending.length && this.pending[0].due <= now) {
      const entry = this.pending.shift()!;
      // Late JS wakeups are not a reason to burst stale animations together.
      if (now - entry.due > 250) { this.skipped++; continue; }
      if (this.active.length === PLAYBACK_LIMITS.active) {
        this.skipped++; continue;
      }
      entry.due = now;
      this.active.push(entry); this.callbacks.start(entry.message, entry.duration, entry.serial);
    }
    const latest = this.active.at(-1)?.message ?? null;
    if ((latest?.id ?? null) !== this.lastEvent) { this.lastEvent = latest?.id ?? null; this.callbacks.event(latest); }
    this.emit();
    const next = Math.min(this.pending[0]?.due ?? Infinity, ...this.active.map((entry) => entry.due + entry.duration));
    if (Number.isFinite(next)) this.timer = this.clock.after(this.drain, Math.max(0, next - this.clock.now()));
  };

  private clearActive() {
    if (this.active.length) { this.active = []; this.callbacks.clear(); }
    if (this.lastEvent !== null) { this.lastEvent = null; this.callbacks.event(null); }
  }
  private stop() {
    if (this.timer !== null) { this.clock.cancel(this.timer); this.timer = null; }
    this.pending = []; this.epoch = null; this.mode = null; this.clearActive();
  }
  private emit() {
    const summary = { queued: this.pending.length, skipped: this.skipped, playing: !!(this.pending.length || this.active.length) };
    const key = JSON.stringify(summary);
    if (key !== this.lastSummary) { this.lastSummary = key; this.callbacks.summary(summary); }
  }
  dispose() { this.stop(); this.emit(); this.disposed = true; }
}

/** Runs on the UI thread; no visible particle remains after its finite flight. */
export function messageMotion(progress: number) {
  'worklet';
  const fraction = Math.max(0, Math.min(1, progress));
  return { fraction, tail: Math.max(0, fraction - 0.22), opacity: fraction > 0 && fraction < 1 ? Math.sin(Math.PI * fraction) : 0 };
}

/** Keep reverse-direction labels upright while following the arrow slope. */
export function arrowLabelAngle(x1: number, y1: number, x2: number, y2: number) {
  let degrees = Math.atan2(y2 - y1, x2 - x1) * 180 / Math.PI;
  if (degrees > 90) degrees -= 180;
  if (degrees < -90) degrees += 180;
  return degrees;
}
