import { describe, expect, it } from 'vitest';
import { arrowLabelAngle, MessagePlayback, messageMotion, PLAYBACK_LIMITS,
  type PlaybackInput, type PlaybackMessage, type PlaybackSummary } from '../../src/features/timestick/cockpit-motion';
const base = 9007199254740993000n;
const event = (id: string, ms: number, kind: PlaybackMessage['kind'] = 'sync'): PlaybackMessage => ({
  id, kind, direction: kind === 'delayRequest' ? 'followerToReference' : 'referenceToFollower',
  observedMonotonicNanoseconds: (base + BigInt(ms) * 1_000_000n).toString(),
  clockDomain: 'host_monotonic_nanoseconds', timeMeaning: 'event_retrieval_completion', generation: 1,
  sequenceID: 3, cookie: 4, hardwareTimestamp: '281474976710654.999999999', messageTimestamp: '281474976710653.999999998',
});
function harness(initial: Partial<PlaybackInput> = {}) {
  let now = 0, id = 0;
  const timers = new Map<number, { at: number; callback: () => void }>();
  const starts: { at: number; message: PlaybackMessage; duration: number; serial: number }[] = [];
  const finishes: { at: number; serial: number }[] = [], clears: number[] = [];
  const active = new Set<number>(), events: (PlaybackMessage | null)[] = [], summaries: PlaybackSummary[] = [];
  const playback = new MessagePlayback({ now: () => now,
    after: (callback, delay) => { timers.set(++id, { at: now + delay, callback }); return id; },
    cancel: (value) => { timers.delete(value as number); } }, {
    start: (message, duration, serial) => { starts.push({ at: now, message, duration, serial }); active.add(serial); },
    finish: (serial) => { finishes.push({ at: now, serial }); active.delete(serial); }, clear: () => { clears.push(now); active.clear(); },
    event: (value) => { events.push(value); }, summary: (value) => { summaries.push(value); },
  });
  let input: PlaybackInput = { source: 'hardware', identityKey: 'run1', messages: [], animate: true,
    replayToken: 0, phase: null, foreground: true, reducedMotion: false, playbackRate: 0.25, ...initial };
  const feed = (messages: readonly PlaybackMessage[], patch: Partial<PlaybackInput> = {}) => {
    input = { ...input, ...patch, messages }; playback.update(input);
  };
  const advance = (ms: number, delayed = false) => {
    const end = now + ms; if (delayed) now = end;
    let count = 0;
    while (timers.size) {
      const next = [...timers].sort((a, b) => a[1].at - b[1].at)[0];
      if (next[1].at > end) break;
      if (++count > 5000) throw new Error('Nonterminating timer');
      timers.delete(next[0]); if (!delayed) now = next[1].at; next[1].callback();
    }
    now = end;
  };
  feed(input.messages);
  return { playback, feed, advance, starts, finishes, clears, active, events, summaries, timers };
}
describe('Observed message playback', () => {
  it('preserves actual order and scaled intervals above the safe integer range', () => {
    const h = harness(); h.feed([event('1', 0), event('2', 125, 'followUp'), event('3', 400, 'delayRequest'), event('4', 650, 'delayResponse')]); h.advance(4500);
    expect(h.starts.map((s) => [s.message.id, s.at])).toEqual([['1', 0], ['2', 500], ['3', 1600], ['4', 2600]]);
    expect(h.starts.map((s) => s.duration)).toEqual([1600, 1600, 1600, 1600]);
    expect(h.starts[0].message.hardwareTimestamp).toBe('281474976710654.999999999');
    expect(h.starts[0].message.messageTimestamp).toBe('281474976710653.999999998');
    expect(h.active.size).toBe(0); expect(h.timers.size).toBe(0); expect(h.events.at(-1)).toBeNull();
  });
  it('does not synthesize missing hardware kinds or any quartet fallback', () => {
    const h = harness(); h.feed([event('1', 0, 'delayRequest')]); h.advance(5000);
    expect(h.starts.map((s) => s.message.kind)).toEqual(['delayRequest']);
    const empty = harness(); empty.feed([]); empty.advance(5000); expect(empty.starts).toEqual([]);
  });
  it('allows an actual Follow_Up without a completed quartet', () => {
    const h = harness(); h.feed([event('f', 0, 'followUp')]); expect(h.starts[0].message.kind).toBe('followUp'); expect(h.events[0]?.id).toBe('f');
  });
  it('allows observed overlaps without imposing protocol order', () => {
    const h = harness(); h.feed([event('response', 0, 'delayResponse'), event('sync', 5), event('f', 5, 'followUp')]); h.advance(20);
    expect(h.starts.map((s) => s.message.id)).toEqual(['response', 'sync', 'f']); expect(h.starts.map((s) => s.at)).toEqual([0, 20, 20]); expect(h.active.size).toBe(3);
  });
  it('preserves spacing between batches even after earlier particles finish', () => {
    const h = harness(), a = event('1', 0), b = event('2', 2000);
    h.feed([a]); h.advance(2000); h.feed([a, b]); h.advance(5999); expect(h.starts).toHaveLength(1);
    h.advance(1); expect(h.starts[1].at).toBe(8000);
  });
  it('deduplicates repeated status rows and ACK updates', () => {
    const h = harness(), a = event('1', 0); h.feed([a]); h.feed([{ ...a }]); h.advance(3000); h.feed([{ ...a }]); expect(h.starts).toHaveLength(1);
  });
  it('keeps historical mounts static until explicit replay and never loops', () => {
    const messages = [event('1', 0), event('2', 10)], h = harness({ messages }); h.advance(5000); expect(h.starts).toEqual([]);
    h.feed(messages, { replayToken: 1, animate: false }); h.advance(2000); expect(h.starts).toHaveLength(2);
    h.feed(messages, { replayToken: 1 }); expect(h.starts).toHaveLength(2);
    const remount = harness({ messages, replayToken: 1 }); remount.advance(5000); expect(remount.starts).toEqual([]);
  });
  it('baselines Follow latest after a frozen parent hides newer records', () => {
    const h = harness(), a = event('1', 0), b = event('2', 500);
    h.feed([a]); h.feed([a], { animate: false }); expect(h.active.size).toBe(0);
    h.feed([a, b], { animate: true }); h.advance(3000); expect(h.starts).toHaveLength(1);
    h.feed([a, b, event('3', 1000)]); expect(h.starts.at(-1)?.message.id).toBe('3');
  });
  it('cancels on run change and consumes its existing replay token', () => {
    const h = harness(), messages = [event('1', 0), event('2', 2000)]; h.feed(messages);
    h.feed(messages, { identityKey: 'run2', replayToken: 1 }); h.advance(10000); expect(h.starts).toHaveLength(1); expect(h.active.size).toBe(0);
    h.feed(messages, { replayToken: 1 }); expect(h.starts).toHaveLength(1);
  });
  it('cancels and consumes updates during reduced motion, lessons and background', () => {
    for (const gate of [{ reducedMotion: true }, { phase: 1 }, { foreground: false }]) {
      const h = harness(), messages = [event('1', 0), event('2', 1000)]; h.feed(messages); h.feed(messages, gate);
      expect(h.active.size).toBe(0); expect(h.timers.size).toBe(0); h.feed(messages, { replayToken: 1 }); h.advance(10000);
      h.feed(messages, { reducedMotion: false, phase: null, foreground: true }); h.advance(10000); expect(h.starts).toHaveLength(1);
    }
  });
  it('baselines speed changes and then replays at the newly selected slow rate', () => {
    const h = harness(), messages = [event('1', 0), event('2', 125)]; h.feed(messages); h.feed(messages, { playbackRate: 0.1 }); h.advance(5000); expect(h.starts).toHaveLength(1);
    h.feed(messages, { replayToken: 1, animate: false }); h.advance(1250);
    expect(h.starts.slice(1).map((s) => s.at)).toEqual([5000, 6250]); expect(h.starts.at(-1)?.duration).toBe(4000);
  });
  it('keeps simulation schedules separate and rejects mixed clock domains', () => {
    const simulated = [event('1', 0), event('2', 125, 'followUp')].map((m) => ({ ...m, clockDomain: 'simulation_nanoseconds' as const, timeMeaning: 'constructed_message_schedule' as const }));
    const h = harness({ source: 'simulation' }); h.feed(simulated); h.advance(500); expect(h.starts).toHaveLength(2);
    const wrong = harness(); wrong.feed(simulated); expect(wrong.starts).toEqual([]);
    const mixed = harness(); mixed.feed([event('1', 0), simulated[1]]); expect(mixed.starts).toEqual([]);
  });
  it('interleaves newly constructed fast-simulation schedules without discarding their earlier messages', () => {
    const h = harness({ source: 'simulation' }), messages: PlaybackMessage[] = [];
    const kinds: PlaybackMessage['kind'][] = ['sync', 'followUp', 'delayRequest', 'delayResponse'];
    for (let sample = 0; sample < 8; sample++) {
      if (sample) h.advance(62.5);
      for (const [index, offset] of [0, 125, 400, 650].entries()) messages.push({
        ...event(`${sample}-${index}`, 0, kinds[index]),
        observedMonotonicNanoseconds: (base + BigInt(sample) * 62_500_000n + BigInt(offset) * 1_000_000n).toString(),
        clockDomain: 'simulation_nanoseconds', timeMeaning: 'constructed_message_schedule',
      });
      messages.sort((a, b) => BigInt(a.observedMonotonicNanoseconds) < BigInt(b.observedMonotonicNanoseconds) ? -1
        : BigInt(a.observedMonotonicNanoseconds) > BigInt(b.observedMonotonicNanoseconds) ? 1 : 0);
      h.feed([...messages]);
    }
    h.advance(6000);
    expect(h.starts.map((value) => [value.message.id, value.at])).toEqual(messages.map((message) =>
      [message.id, Number(BigInt(message.observedMonotonicNanoseconds) - base) / 250_000]));
    expect(h.starts).toHaveLength(32); expect(h.summaries.at(-1)?.skipped).toBe(0); expect(h.timers.size).toBe(0);
  });
  it('does not relax the hardware observation high-water mark for new IDs', () => {
    const h = harness(); h.feed([event('first', 100)]); h.feed([event('late', 0), event('first', 100), event('next', 200)]); h.advance(5000);
    expect(h.starts.map((value) => value.message.id)).toEqual(['first', 'next']);
  });
  it('rejects reversed time, duplicate IDs, wrong direction and invalid timestamps', () => {
    for (const messages of [[event('1', 10), event('2', 0)], [event('1', 0), event('1', 0)], [{ ...event('1', 0), direction: 'followerToReference' as const }], [{ ...event('1', 0), observedMonotonicNanoseconds: '18446744073709551616' }]]) {
      const h = harness(); h.feed(messages); h.advance(5000); expect(h.starts).toEqual([]);
    }
  });
  it('bounds stale history while preserving the retained suffix spacing', () => {
    const h = harness({ playbackRate: 0.1 }); h.feed(Array.from({ length: 17 }, (_, i) => event(String(i), i * 1000)));
    expect(h.starts[0].message.id).toBe('13'); expect(h.summaries.at(-1)?.skipped).toBe(13);
    h.advance(35000); expect(h.starts.map((s) => s.message.id)).toEqual(['13', '14', '15', '16']); expect(h.starts.map((s) => s.at)).toEqual([0, 10000, 20000, 30000]); expect(h.timers.size).toBe(0);
  });
  it('bounds pending history and active overlaps with exact omission counts', () => {
    const h = harness(); h.feed(Array.from({ length: 600 }, (_, i) => event(String(i), 0)));
    expect(h.active.size).toBe(PLAYBACK_LIMITS.active); expect(h.summaries.at(-1)?.skipped).toBe(568);
    expect(h.summaries.at(-1)?.queued).toBeLessThanOrEqual(PLAYBACK_LIMITS.pending); h.advance(5000); expect(h.active.size).toBe(0);
  });
  it('preserves complete slow flights while incoming simulation repeatedly sheds a growing backlog', () => {
    const h = harness({ source: 'simulation', playbackRate: 0.1 }), messages: PlaybackMessage[] = [];
    const kinds: PlaybackMessage['kind'][] = ['sync', 'followUp', 'delayRequest', 'delayResponse'];
    for (let sample = 0; sample <= 40; sample++) {
      if (sample) h.advance(250);
      for (const [index, offset] of [0, 125, 400, 650].entries()) messages.push({
        ...event(`${sample}-${index}`, sample * 1000 + offset, kinds[index]),
        clockDomain: 'simulation_nanoseconds', timeMeaning: 'constructed_message_schedule',
      });
      h.feed([...messages]);
      expect(h.active.size).toBeLessThanOrEqual(PLAYBACK_LIMITS.active);
      expect(h.summaries.at(-1)?.queued).toBeLessThanOrEqual(PLAYBACK_LIMITS.pending);
    }
    expect(h.starts[0]).toMatchObject({ at: 0, duration: 4000 });
    expect(h.finishes.find(value => value.serial === h.starts[0].serial)?.at).toBe(4000);
    expect(h.starts.slice(1).every(value => value.at >= 4000)).toBe(true);
    expect(h.clears).toEqual([]); expect(h.summaries.at(-1)!.skipped).toBeGreaterThan(0);
    for (const finish of h.finishes) {
      const start = h.starts.find(value => value.serial === finish.serial)!;
      expect(finish.at - start.at).toBe(start.duration);
    }
    h.advance(40000); expect(h.timers.size).toBe(0); expect(h.active.size).toBe(0);
  });
  it('omits excess overlapping arrivals without evicting a visible pulse', () => {
    const h = harness({ playbackRate: 0.1 }); h.feed([event('first', 0)]);
    h.feed([event('first', 0), ...Array.from({ length: 40 }, (_, i) => event(`burst${i}`, 100))]); h.advance(1000);
    expect(h.active.size).toBe(32); expect(h.active.has(h.starts[0].serial)).toBe(true); expect(h.finishes).toEqual([]);
    expect(h.summaries.at(-1)?.skipped).toBe(9); h.advance(3000);
    expect(h.finishes).toContainEqual({ serial: h.starts[0].serial, at: 4000 });
  });
  it('gives a slightly delayed accepted start its complete visual flight', () => {
    const h = harness({ playbackRate: 0.1 }); h.feed([event('1', 0), event('2', 100)]); h.advance(1100, true);
    const second = h.starts[1]; expect(second.at).toBe(1100); h.advance(4000);
    expect(h.finishes).toContainEqual({ serial: second.serial, at: 5100 });
  });
  it('skips stale events after a delayed JS wakeup rather than bursting them', () => {
    const h = harness(); h.feed([event('1', 0), event('2', 100), event('3', 200)]); h.advance(3000, true);
    expect(h.starts).toHaveLength(1); expect(h.summaries.at(-1)?.skipped).toBe(2); expect(h.timers.size).toBe(0);
  });
  it('bounds long gaps and cancels all timers and active particles on dispose', () => {
    const h = harness(); h.feed([event('1', 0)]); h.advance(2000); h.feed([event('1', 0), event('2', 60000)]);
    expect(h.summaries.at(-1)?.skipped).toBe(1); expect(h.timers.size).toBe(0);
    h.feed([event('3', 61000), event('4', 62000)]); h.playback.dispose(); h.advance(10000);
    expect(h.active.size).toBe(0); expect(h.timers.size).toBe(0); expect(h.summaries.at(-1)?.playing).toBe(false);
    const count = h.starts.length; h.feed([event('5', 63000)]); expect(h.starts).toHaveLength(count);
  });
  it('tilts every label along its arrow and keeps reverse-direction text upright', () => {
    for (const width of [240, 280, 520, 900]) {
      const left = 44, right = width - 44;
      for (const [x1, y1, x2, y2] of [[left, 58, right, 94], [left, 133, right, 153], [right, 215, left, 249], [left, 286, right, 304]]) {
        const angle = arrowLabelAngle(x1, y1, x2, y2); expect(angle).not.toBe(0); expect(angle).toBeGreaterThanOrEqual(-90); expect(angle).toBeLessThanOrEqual(90);
        expect(Math.tan(angle * Math.PI / 180)).toBeCloseTo((y2 - y1) / (x2 - x1));
      }
    }
  });
  it('hides the particle outside its finite visual flight', () => {
    expect(messageMotion(0).opacity).toBe(0); expect(messageMotion(1).opacity).toBe(0); expect(messageMotion(3).opacity).toBe(0); expect(messageMotion(0.5).opacity).toBe(1);
  });
});
