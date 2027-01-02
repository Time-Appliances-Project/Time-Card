import { describe, expect, it } from 'vitest';
import { messageExchange, observedMessagePlayback, simulationMessagePlayback } from '../../src/features/timestick/dashboard-messages';
import type { V3MeasuredSample, V3ObservedMessage, V3RunStatus } from '../../src/features/timestick/native';
import type { TimingSample } from '../../src/features/timestick/simulation';
import { lifecycleRunView, type LifecycleRunStatus } from '../../src/features/timestick/v3-lifecycle';

const event = (extra: Partial<V3ObservedMessage> = {}): V3ObservedMessage => ({
  id: 'run/3/1/1/0', order: 1, kind: 'sync', direction: 'referenceToFollower', generation: 3, clockGeneration: 3,
  eventSequence: 1, cookie: 0, sequenceID: 12, domain: 0, sourceClockIdentity: '0011223344556677', sourcePortNumber: 1,
  twoStep: true, observedMonotonicNanoseconds: '9007199254740993000', clockDomain: 'host_monotonic_nanoseconds',
  timeMeaning: 'event_retrieval_completion', frameOrigin: 'received_event', matchesRun: true, sampleAcceptanceProven: false,
  hardwareTimestamp: '281474976710655.000000001', ...extra,
});
const point = (extra: Partial<V3MeasuredSample> = {}): V3MeasuredSample => ({
  hostMonotonicNanoseconds: '9007199254741993000', generation: 3, syncSequence: 12, delaySequence: 8, cookie: 7,
  offsetNanoseconds: 25, meanPathDelayNanoseconds: 240, t1: '1000.000000001', t2: '1000.000000266',
  t3: '1000.001000266', t4: '1000.001000481', ...extra,
});
const status = (extra: Partial<V3RunStatus> = {}): V3RunStatus => ({
  connected: true, running: true, state: 'running', stage: 'Receiving', samples: [point()],
  frequencyRestoration: 'not_required', restorationExplanation: '', measuredControlRunCompleted: false,
  ptpSynchronized: false, reportAvailable: false, ...extra,
});
const simulated = (extra: Partial<TimingSample> = {}) => ({ seconds: 2, accepted: true, reference: true,
  offsetNs: 10, pathDelayNs: 50_000, correctionPpb: 0, state: 'acquiring', ...extra }) as TimingSample;

describe('Observed message playback provenance', () => {
  it('retains exact observation and device timestamps without inferring Follow_Up', () => {
    const result = observedMessagePlayback(status({ observedMessages: [event()] }));
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0]).toMatchObject({ kind: 'sync', observedMonotonicNanoseconds: '9007199254740993000',
      hardwareTimestamp: '281474976710655.000000001', timeMeaning: 'event_retrieval_completion' });
    expect(result.messages.some(message => message.kind === 'followUp')).toBe(false);
    expect(result.rejected).toBe(0);
  });

  it('does not create messages from completed quartets or packet diagnostics', () => {
    expect(observedMessagePlayback(status()).messages).toEqual([]);
    expect(observedMessagePlayback(status({ kind: 'packet_diagnostic', observedMessages: [event()] })).messages).toEqual([]);
    expect(observedMessagePlayback(null).messages).toEqual([]);
  });

  it('excludes other traffic, duplicate IDs, wrong directions and unsafe clock values', () => {
    const rows = [event(), event({ matchesRun: false }), event(), event({ id: 'wrong-direction', direction: 'followerToReference' }),
      event({ id: 'bad-time', observedMonotonicNanoseconds: '18446744073709551616' }),
      event({ id: 'bad-domain', clockDomain: 'simulation_nanoseconds' as V3ObservedMessage['clockDomain'] }),
      event({ id: 'bad-stamp', hardwareTimestamp: '1000.1000000000' })];
    const result = observedMessagePlayback(status({ observedMessages: rows }));
    expect(result.messages).toHaveLength(1); expect(result.otherTraffic).toBe(1); expect(result.rejected).toBe(5);
  });

  it('retains real Follow_Up only when supplied and permits equal retrieval timestamps', () => {
    const result = observedMessagePlayback(status({ observedMessages: [event(), event({ id: 'actual-follow-up', kind: 'followUp',
      hardwareTimestamp: undefined, twoStep: null })] }));
    expect(result.messages.map(message => message.kind)).toEqual(['sync', 'followUp']);
    expect(result.messages[1].hardwareTimestamp).toBeUndefined();
  });

  it('rejects backwards retrieval time and reports native plus view eviction', () => {
    const rows = Array.from({ length: 514 }, (_, index) => event({ id: `event-${index}`,
      observedMonotonicNanoseconds: String(9007199254740993000n + BigInt(index)) }));
    const result = observedMessagePlayback(status({ observedMessages: rows, observedMessagesDropped: 5 }));
    expect(result.messages).toHaveLength(512); expect(result.messages[0].id).toBe('event-2'); expect(result.dropped).toBe(7);
    expect(observedMessagePlayback(status({ observedMessages: [event(), event({ id: 'older',
      observedMonotonicNanoseconds: '9007199254740992999' })] })).rejected).toBe(1);
  });

  it('matches each message to its own quartet instead of the latest measurement', () => {
    const state = status({ samples: [point(), point({ cookie: 9, syncSequence: 13, delaySequence: 10, t1: '1001.000000001' })] });
    const sync = observedMessagePlayback(status({ observedMessages: [event({ hardwareTimestamp: point().t2 })] })).messages[0];
    expect(messageExchange(sync, state)?.t1).toBe('1000.000000001');
    expect(messageExchange({ ...sync, kind: 'followUp', messageTimestamp: point().t1 }, state)?.cookie).toBe(7);
    expect(messageExchange({ ...sync, kind: 'delayRequest', sequenceID: 8, cookie: 7, hardwareTimestamp: point().t3 }, state)?.cookie).toBe(7);
    expect(messageExchange({ ...sync, kind: 'delayRequest', sequenceID: 8, cookie: 99 }, state)).toBeNull();
    expect(messageExchange({ ...sync, kind: 'delayResponse', sequenceID: 10, messageTimestamp: point().t4 }, state)?.cookie).toBe(9);
    expect(messageExchange({ ...sync, generation: 4 }, state)).toBeNull();
  });

  it('leaves cards blank for missing or ambiguous correlation, and deduplicates ACK replacement', () => {
    const message = observedMessagePlayback(status({ observedMessages: [event({ hardwareTimestamp: point().t2 })] })).messages[0];
    expect(messageExchange(message, status({ samples: [] }))).toBeNull();
    expect(messageExchange(message, status({ samples: [point(), point({ cookie: 8 })] }))).toBeNull();
    expect(messageExchange(message, status({ samples: [point(), point({ acknowledgedCorrectionPPB: -30 })] }))?.acknowledgedCorrectionPPB).toBe(-30);
  });

  it('keeps overlapping fast simulation schedules chronological across batches', () => {
    for (const interval of [0.5, 0.0625]) {
      const result = simulationMessagePlayback([simulated({ seconds: interval }), simulated({ seconds: interval * 2 })]);
      const ticks = result.messages.map(message => BigInt(message.observedMonotonicNanoseconds));
      expect(ticks.every((time, index) => !index || time >= ticks[index - 1])).toBe(true);
      expect(result.messages).toHaveLength(8);
      expect(new Set(result.messages.map(message => message.id)).size).toBe(8);
    }
  });

  it('leaves cards empty when IDs match but timestamp content does not', () => {
    const message = observedMessagePlayback(status({ observedMessages: [event()] })).messages[0];
    expect(messageExchange(message, status())).toBeNull();
    expect(messageExchange({ ...message, kind: 'followUp' }, status())).toBeNull();
    expect(messageExchange({ ...message, kind: 'delayResponse', sequenceID: 8, messageTimestamp: '999.000000001' }, status())).toBeNull();
  });

  it('builds simulation messages only in a separate declared clock domain', () => {
    const result = simulationMessagePlayback([simulated(), simulated({ seconds: 3, reference: false })]);
    expect(result.messages.map(message => message.kind)).toEqual(['sync', 'followUp', 'delayRequest', 'delayResponse']);
    expect(result.messages.map(message => message.observedMonotonicNanoseconds)).toEqual(['2000000000', '2125000000', '2400000000', '2650000000']);
    expect(result.messages.every(message => message.clockDomain === 'simulation_nanoseconds' &&
      message.timeMeaning === 'constructed_message_schedule' && message.hardwareTimestamp === undefined)).toBe(true);
    expect(result.exchanges.get(result.messages[0].id)?.provenance).toBe('educational_construction');
    expect(simulationMessagePlayback([]).messages).toEqual([]);
  });

  it('forwards v2 observations without claiming sample acceptance or adding capabilities', () => {
    const messages = [event()];
    const view = lifecycleRunView({ samples: [], state: 'running', observedMessages: messages, observedMessagesDropped: 3,
      observedMessageClockDomain: 'host_monotonic_nanoseconds', observedMessageTimeMeaning: 'event_retrieval_completion',
      protocol: 'TSV3v2', stage: 'Receiving', connected: true, serviceRestartRequired: false, restoration: 'not_required',
      restorationExplanation: '', controlCompleted: false, hasExport: false, ptpSynchronized: false,
      independentHardwareRestorationVerified: false, timingEvidenceSource: 'last_explicit_run' } satisfies LifecycleRunStatus);
    expect(view.observedMessages).toBe(messages); expect(view.observedMessagesDropped).toBe(3);
    expect(view.observedMessages?.[0].sampleAcceptanceProven).toBe(false);
    expect(view.connection).toBeUndefined(); expect(view.ptpSynchronized).toBe(false);
  });
});
