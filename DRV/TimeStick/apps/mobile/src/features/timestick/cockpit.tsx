import { useCallback, useMemo, useState } from 'react';
import { Pressable, StyleSheet, useWindowDimensions, View } from 'react-native';
import { Text } from '@/components/text';
import { buildHardwareCockpit, buildSimulationCockpit, type CockpitExchange } from './cockpit-data';
import { cockpitColors as c, CockpitDiagram, CockpitTimestamps, type CockpitPlaybackPhase } from './cockpit-diagram';
import { exportTimeStickFile } from './export';
import { validateConfig } from './model';
import { samplesCSV } from './simulation';
import { TelemetryDashboard } from './telemetry-dashboard';
import type { useTimeStick } from './use-timestick';
import { V3DevicePanel, V3FollowerPanel, V3RunPanel } from './v3-hardware-panel';
import { ipv4Addresses, v3Interfaces } from './v3-hardware';
import { unresolvedLifecycleStop } from './v3-lifecycle';
import { messageExchange, observedMessagePlayback, simulationMessagePlayback } from './dashboard-messages';
import type { PlaybackMessage, PlaybackSummary } from './cockpit-motion';

export type TimeStickCockpitProps = {
  lab: ReturnType<typeof useTimeStick>;
  fullScreen: boolean;
  simulationOnly?: boolean;
  onToggleFullScreen: () => void;
};

/** Receives the screen's single live controller. Opening this view starts no work. */
export function TimeStickCockpit({ lab, fullScreen, onToggleFullScreen, simulationOnly = false }: TimeStickCockpitProps) {
  const h = lab.hardware, simulated = lab.mode === 'simulation';
  const { width: windowWidth, fontScale } = useWindowDimensions();
  const [width, setWidth] = useState(windowWidth);
  const wide = width >= 880 * Math.max(1, fontScale);
  const [controls, setControls] = useState(false);
  const [animationEnabled, setAnimationEnabled] = useState(true);
  const [animationReplay, setAnimationReplay] = useState(0);
  const [playbackRate, setPlaybackRate] = useState(0.1);
  const [playingMessage, setPlayingMessage] = useState<{ key: string; message: PlaybackMessage } | null>(null);
  const [playbackSummary, setPlaybackSummary] = useState<PlaybackSummary>({ queued: 0, skipped: 0, playing: false });
  const [frozen, setFrozen] = useState<{ key: string; exchange: CockpitExchange | null; messages: PlaybackMessage[] } | null>(null);
  const [lesson, setLesson] = useState<{ key: string; phase: CockpitPlaybackPhase } | null>(null);
  const runKey = simulated ? `simulation-${lab.runId}` : `hardware-${h.status?.runId ?? 'none'}`;
  const model = useMemo(() => simulated ? buildSimulationCockpit(lab.samples.at(-1), lab.running) : buildHardwareCockpit(h.status),
    [simulated, lab.samples, lab.running, h.status]);
  const observed = useMemo(() => observedMessagePlayback(h.status), [h.status]);
  const visual = useMemo(() => simulationMessagePlayback(simulated ? lab.samples : []), [simulated, lab.samples]);
  const liveMessages = simulated ? visual.messages : observed.messages;
  const paused = frozen?.key === runKey;
  const activeMessage = playingMessage?.key === runKey ? playingMessage.message : null;
  const matched = activeMessage ? simulated ? visual.exchanges.get(activeMessage.id) ?? null : messageExchange(activeMessage, h.status) : null;
  const exchange = paused ? frozen.exchange : activeMessage ? matched : model.exchange;
  const selectedMessages = exchange ? liveMessages.filter(message => {
    const match = simulated ? visual.exchanges.get(message.id) : messageExchange(message, h.status);
    return match?.generation === exchange.generation && match?.cookie === exchange.cookie && match?.t1 === exchange.t1;
  }) : liveMessages.slice(-32);
  const messages = paused ? frozen.messages : liveMessages;
  const phase = paused && lesson?.key === runKey ? lesson.phase : null;
  const playbackEvent = useCallback((message: PlaybackMessage | null) => {
    setPlayingMessage(message ? { key: runKey, message } : null);
  }, [runKey]);
  const freeze = () => { setFrozen({ key: runKey, exchange, messages: selectedMessages }); setLesson(null); };
  const observationOffset = activeMessage && liveMessages.length
    ? Number(BigInt(activeMessage.observedMonotonicNanoseconds) - BigInt(liveMessages[0].observedMonotonicNanoseconds)) / 1e9 : null;
  const messageNames = { sync: 'Sync', followUp: 'Follow_Up', delayRequest: 'Delay_Req', delayResponse: 'Delay_Resp' };
  const running = simulated ? lab.running : h.running;
  const busy = simulated ? lab.busy : h.busy;
  const canStart = simulated ? !validateConfig(lab.config).length : h.canStart && !h.errors.length;
  const selectedInterface = v3Interfaces(lab.snapshot).find(item => item.name === h.draft.interfaceName);
  const selectedAddresses = selectedInterface ? ipv4Addresses(selectedInterface) : [];
  const controlAddressReady = h.serviceProtocol !== 'v2' || selectedAddresses.includes(h.draft.localIPv4);
  const canIdentify = h.available && !lab.busy && !h.busy && !h.running && selectedAddresses.length > 0 && controlAddressReady;
  const stage = simulated ? lab.running ? 'Visual Rep. running' : 'Visual Rep. ready' : h.status?.stage ||
    (h.management ? 'Management READY. Timing has not started.' : 'Use Identify to check the timing service before Start.');
  const samples = simulated ? lab.samples : h.samples;
  const current = simulated ? lab.samples.at(-1) : undefined;
  const metric = (value: number | null | undefined, unit: string) => value == null || !Number.isFinite(value)
    ? 'Not recorded' : `${value.toLocaleString(undefined, { maximumFractionDigits: 2 })} ${unit}`;

  const start = () => simulated ? void lab.action(lab.start) : void h.action(h.start);
  const identify = () => { if (canIdentify) void h.action(h.identify); };
  const stop = () => simulated ? lab.stop() : void h.action(h.stop);
  const exportRun = () => simulated
    ? void lab.action(() => exportTimeStickFile('timestick-simulation.csv', samplesCSV(lab.samples), 'text/csv'))
    : void h.action(async () => { const file = await h.exportRun(); await exportTimeStickFile(file.fileName, file.json); });

  return <View style={styles.root} onLayout={(event) => setWidth(event.nativeEvent.layout.width)}>
    <View style={styles.heading}>
      <View style={styles.titleBlock}>
        <Text style={styles.eyebrow}>TIMESTICK / TIMING LABORATORY</Text>
        <Text accessibilityRole="header" style={styles.title}>PTP dashboard</Text>
        <Text style={styles.subtitle}>Two clocks. Follow the messages between them.</Text>
      </View>
      <Button label={fullScreen ? 'Exit full screen' : 'Full screen'} onPress={onToggleFullScreen} />
    </View>

    <View style={styles.toolbar}>
      <View style={styles.modeSwitch}>
        {(simulationOnly ? ['simulation'] as const : ['hardware', 'simulation'] as const).map((mode) => <Pressable key={mode} accessibilityRole="button"
          accessibilityLabel={`Dashboard mode: ${mode === 'hardware' ? 'Hardware' : 'Simulation'}`}
          accessibilityState={{ selected: lab.mode === mode, disabled: lab.busy || h.busy || h.running }}
          disabled={lab.busy || h.busy || h.running} onPress={() => lab.changeMode(mode)}
          style={[styles.mode, lab.mode === mode && styles.modeSelected]}>
          <Text style={[styles.modeText, lab.mode === mode && styles.modeTextSelected]}>{mode === 'hardware' ? 'Hardware' : 'Simulation'}</Text>
        </Pressable>)}
      </View>
      <View style={styles.buttons}>
        {!simulated ? <Button label="Identify" disabled={!canIdentify} onPress={identify} /> : null}
        {running ? <Button label={h.status?.state === 'stopping' && !simulated ? 'Stopping…' : simulated ? 'Stop simulation' : 'Stop hardware run'}
          disabled={busy || (!simulated && h.status?.state === 'stopping')} onPress={stop} tone="stop" />
          : <Button label={simulated ? 'Start simulation' : 'Start follower'} disabled={busy || !canStart} onPress={start} tone="primary" />}
        <Button label={controls ? 'Hide controls' : 'Controls'} expanded={controls} onPress={() => setControls(!controls)} />
        <Button label={simulated ? 'Export simulation' : 'Export raw run'} disabled={busy || running || (simulated ? !samples.length : !h.available || !h.status?.reportAvailable)} onPress={exportRun} />
      </View>
    </View>

    {!simulated ? <View style={styles.interfaceSummary}>
      <Text selectable style={styles.detail}>Interface: {h.draft.interfaceName || 'None selected'} · IPv4: {selectedAddresses.join(', ') || 'Not available'}</Text>
      {!selectedInterface ? <Text style={styles.detail}>{h.draft.interfaceName ? 'The selected interface is unavailable.' : 'No interface selected.'} Open Controls to choose your Time Stick interface.</Text>
        : !selectedAddresses.length ? <Text style={styles.detail}>Waiting for an IPv4 address on this interface. Check its Ethernet settings.</Text>
          : !controlAddressReady ? <Text style={styles.detail}>V2 source draft: {h.draft.localIPv4 || 'Not selected'}. Choose this interface’s local IPv4 in Controls.</Text> : null}
    </View> : null}

    <View style={styles.statusCard}>
      <View style={styles.statusLine}>
        <View style={[styles.dot, { backgroundColor: simulated ? c.amber : running ? c.teal : c.muted }]} />
        <Text style={[styles.statusLabel, simulated && { color: c.amber }]}>{simulated ? 'VISUAL REP. · SIMULATION' : running ? 'HARDWARE MESSAGE OBSERVATIONS' : 'RECORDED HARDWARE EXCHANGES'}</Text>
        <Text style={styles.count}>{simulated ? samples.length : model.sampleCount} samples</Text>
      </View>
      <Text accessibilityLiveRegion="polite" style={styles.stage}>{stage}</Text>
      <Text style={styles.detail}>{simulated ? 'Synthetic clock relationships and servo samples. No device timestamps or network packets.' :
        'Actual device events and completed exchanges from the native follower. Measured timestamps do not by themselves establish clock lock or timing accuracy.'}</Text>
      {!simulated && (h.error || h.status?.error) ? <Text selectable style={styles.error}>{h.error || h.status?.error}</Text> : null}
      {simulated && lab.message ? <Text selectable style={styles.detail}>{lab.message}</Text> : null}
      {!simulated && model.rejectedSamples ? <Text style={styles.error}>{model.rejectedSamples} incomplete or invalid sample records are excluded from this diagram.</Text> : null}
      {!simulated && h.status?.restorationExplanation ? <Text selectable style={styles.detail}>{h.status.restorationExplanation}</Text> : null}
      {!simulated && unresolvedLifecycleStop(h.lifecycleStatus ?? null) ? <Text selectable style={styles.error}>STOP remains unresolved. Socket closure does not prove hardware restoration. Retain the raw report.</Text> : null}
      {!simulated && h.lifecycleStatus?.serviceRestartRequired ? <Text style={styles.detail}>The timing service must restart before a new owner can connect. Use Identify to check it.</Text> : null}
    </View>

    {controls ? <View style={styles.controls}>
      {simulated ? <>
        <Text style={styles.controlTitle}>Visual Rep. controls</Text>
        <Text style={styles.controlBody}>Uses the current simulation profile. Hardware settings and the native PI gains are unchanged.</Text>
        <View style={styles.buttons}>
          <Button label="Remove reference" disabled={!running} onPress={() => lab.setReference(false)} />
          <Button label="Restore reference" disabled={!running} onPress={() => lab.setReference(true)} />
          <Button label="Inject +10 µs phase" disabled={!running} onPress={lab.injectPhase} />
        </View>
      </> : <><V3DevicePanel hardware={h} snapshot={lab.snapshot} /><V3FollowerPanel hardware={h} /><V3RunPanel hardware={h} /></>}
    </View> : null}

    <View style={styles.metrics}>
      <Reading label="OFFSET" value={metric(simulated ? current?.accepted ? current.offsetNs : undefined : model.exchange?.offsetNanoseconds, 'ns')}
        detail="Follower minus reference" color={c.teal} />
      <Reading label="MEAN PATH DELAY" value={metric(simulated ? current?.accepted ? current.pathDelayNs : undefined : model.exchange?.meanPathDelayNanoseconds, 'ns')}
        detail="Estimated one-way delay" color={c.cyan} />
      <Reading label={simulated ? "FREQUENCY" : "Last measurement correction"} value={metric(simulated ? current?.correctionPpb : model.exchange?.acknowledgedCorrectionPPB, 'ppb')}
        detail={simulated ? 'Model correction' : 'Acknowledged for this measurement'} color={c.amber} />
    </View>

    <View style={styles.exchangePanel}>
      <View style={styles.exchangeHeader}>
        <View style={styles.titleBlock}>
          <Text accessibilityRole="header" style={styles.sectionTitle}>Timestamp Exchange</Text>
          <Text style={styles.detail}>{exchange ? simulated ? 'Constructed from the selected simulation sample' :
            `Generation ${exchange.generation} · Sync ${exchange.syncSequence} · Delay ${exchange.delaySequence} · Cookie ${exchange.cookie}` : 'No accepted timestamp quartet'}</Text>
        </View>
        <Button label={paused ? 'Follow latest' : 'Freeze exchange'} disabled={!exchange && !liveMessages.length}
          onPress={() => { if (paused) { setFrozen(null); setLesson(null); } else freeze(); }} />
      </View>
      {paused ? <Text style={styles.pauseNote}>Frozen exchange. The run and graphs continue independently.</Text> : null}
      <View style={styles.buttons}>
        <Button label={animationEnabled ? 'Auto animation on' : 'Auto animation off'} onPress={() => setAnimationEnabled(!animationEnabled)} />
        <Button label="Replay messages" disabled={!selectedMessages.length} onPress={() => {
          freeze(); setAnimationReplay(value => value + 1);
        }} />
      </View>
      <View style={styles.buttons}>
        {([0.1, 0.25, 0.5, 1] as const).map(rate => <Button key={rate} label={`Playback speed: ${rate}×`}
          tone={playbackRate === rate ? 'primary' : undefined} onPress={() => setPlaybackRate(rate)} />)}
      </View>
      <Text style={styles.detail}>{simulated ? 'Visual Rep. uses a constructed message schedule.' :
        'Message starts follow device-event retrieval intervals. These are local observations, not Ethernet arrival times.'}
        {' '}Playback is slowed to {playbackRate}×; particle flight is a visual effect, not measured transit.</Text>
      <Text style={styles.detail}>{playbackSummary.queued} queued · {playbackSummary.skipped + (simulated ? 0 : observed.dropped)} omitted from this bounded playback.
        {!simulated && !liveMessages.length ? ' Waiting for actual message events. Completed quartets do not create traffic.' : ''}</Text>
      {!simulated && (observed.rejected || observed.otherTraffic) ? <Text style={styles.detail}>
        {observed.rejected} invalid records and {observed.otherTraffic} messages outside the configured path are excluded.
      </Text> : null}
      <CockpitLesson phase={phase} available={!!exchange} source={lab.mode}
        onStep={() => { if (exchange) { setFrozen({ key: runKey, exchange, messages: selectedMessages }); setLesson({ key: runKey, phase: 0 }); } }}
        onNext={() => { if (phase !== null && phase < 3) setLesson({ key: runKey, phase: (phase + 1) as CockpitPlaybackPhase }); }}
        onReplay={() => { if (phase !== null) setLesson({ key: runKey, phase: 0 }); }}
        onOverview={() => setLesson(null)} />
      <View style={[styles.exchangeGrid, wide && styles.exchangeWide]}>
        <View style={[styles.diagramColumn, wide && styles.diagramWide]}><CockpitDiagram exchange={exchange} source={lab.mode} phase={phase}
          animate={animationEnabled && running && !paused && phase === null} replayToken={animationReplay} identityKey={runKey}
          messages={messages} playbackRate={playbackRate} onPlaybackEvent={playbackEvent} onPlaybackSummary={setPlaybackSummary} /></View>
        <View style={[styles.timestampsColumn, wide && styles.timestampsWide]}><CockpitTimestamps exchange={exchange} source={lab.mode} /></View>
      </View>
      <View style={[styles.lessonExplanation, styles.playbackEvent]}>
        <Text style={styles.lessonTitle}>{activeMessage ? messageNames[activeMessage.kind] : 'Message playback'}{activeMessage?.sequenceID != null ? ` · sequence ${activeMessage.sequenceID}` : ''}</Text>
        <Text selectable style={styles.lessonBody}>{activeMessage ? [
          activeMessage.hardwareTimestamp ? `Local hardware event ${activeMessage.hardwareTimestamp}` : null,
          activeMessage.messageTimestamp ? `Carried PTP timestamp ${activeMessage.messageTimestamp}` : null,
          observationOffset !== null && observationOffset >= 0 ? `${simulated ? 'Constructed' : 'Observed'} +${observationOffset.toFixed(6)} s` : null,
          !activeMessage.hardwareTimestamp && !activeMessage.messageTimestamp ? simulated ? 'Visual Rep. message' : 'Timestamp unavailable for this message' : null,
        ].filter(Boolean).join('\n') : playbackSummary.queued ? 'Waiting for the next recorded message' : 'No message playing'}
          {'\n'}Cards require matching identifiers and timestamp content. Message acceptance is not established. Concurrent messages may overlap.</Text>
      </View>
    </View>

    <View style={styles.trendsHeading}>
      <Text accessibilityRole="header" style={styles.sectionTitle}>Latest servo telemetry</Text>
      <Text style={styles.detail}>One shared graph window for offset, path delay and correction. Exports retain the complete stored run.</Text>
    </View>
    <TelemetryDashboard key={runKey} samples={samples} source={lab.mode} running={running}
      servoName={simulated ? lab.activeConfig?.servo.kind.toUpperCase() : 'Native PI'}
      recordedLockSeconds={simulated ? lab.firstLockSeconds : undefined}
      lockThresholdNs={simulated ? (lab.activeConfig ?? lab.config).servo.lockThresholdNs : 0} />
  </View>;
}

const lessonSteps = [
  { name: 'Sync: T1 and T2', text: 'The reference timestamps Sync transmission as T1. The follower records reception as T2 on its own clock. Their difference includes both clock offset and travel time, so it is not an offset measurement by itself.' },
  { name: 'Follow_Up: if Sync is two-step', text: 'In two-step PTP, a later Follow_Up carries the precise T1 value. Automatic playback shows Follow_Up only when the device reports that message. The manually highlighted arrow explains the protocol; it does not establish that this message was observed.' },
  { name: 'Delay_Req: T3 and T4', text: 'The follower timestamps Delay_Req transmission as T3. The reference records its arrival as T4. These are events on two different clocks, covering the reverse direction of the exchange.' },
  { name: 'Delay_Resp: carrying T4', text: 'Delay_Resp carries the already-recorded T4 back to the follower. Its own transmission and reception times are not part of this quartet. Correction fields and path assumptions also affect the timing estimate, so the dashboard displays the reported estimate instead of recomputing it from incomplete evidence.' },
] as const;

/** User-controlled schematic playback does not schedule packets or alter the run. */
export function CockpitLesson({ phase, available, source = 'hardware', onStep, onNext, onReplay, onOverview }: {
  phase: CockpitPlaybackPhase | null; available: boolean;
  source?: 'hardware' | 'simulation';
  onStep: () => void; onNext: () => void; onReplay: () => void; onOverview: () => void;
}) {
  return <View style={styles.lesson}>
    <View style={styles.buttons}>
      {phase === null ? <Button label="Step through" disabled={!available} onPress={onStep} /> : <>
        <Button label="Next message" disabled={phase === 3} onPress={onNext} tone="primary" />
        <Button label="Restart steps" onPress={onReplay} />
        <Button label="Show all messages" onPress={onOverview} />
      </>}
    </View>
    <Text style={styles.detail}>User-stepped schematic playback of a frozen quartet. Highlight order is schematic, not recorded packet-arrival timing.</Text>
    {phase !== null ? <View accessibilityLiveRegion="polite" style={styles.lessonExplanation}>
      <Text style={styles.lessonTitle}>{phase + 1} / 4 · {lessonSteps[phase].name}</Text>
      <Text style={styles.lessonBody}>{source === 'simulation' && phase === 1
        ? 'In two-step PTP, a later Follow_Up carries the precise T1 value. This is an illustrative message in the Visual Rep. No packet or receipt time was observed.'
        : lessonSteps[phase].text}</Text>
    </View> : null}
  </View>;
}

function Reading({ label, value, detail, color }: { label: string; value: string; detail: string; color: string }) {
  return <View style={styles.metric}>
    <Text style={styles.metricLabel}>{label}</Text><Text selectable style={[styles.metricValue, { color }]}>{value}</Text>
    <Text style={styles.detail}>{detail}</Text>
  </View>;
}

function Button({ label, onPress, disabled = false, tone, expanded }: {
  label: string; onPress: () => void; disabled?: boolean; tone?: 'primary' | 'stop'; expanded?: boolean;
}) {
  return <Pressable accessibilityRole="button" accessibilityLabel={label} accessibilityState={{ disabled, expanded }}
    disabled={disabled} onPress={onPress} style={[styles.button, tone === 'primary' && styles.primaryButton,
      tone === 'stop' && styles.stopButton, disabled && styles.disabled]}>
    <Text style={[styles.buttonText, tone === 'primary' && styles.primaryButtonText, tone === 'stop' && styles.stopButtonText]}>{label}</Text>
  </Pressable>;
}

const styles = StyleSheet.create({
  root: { backgroundColor: c.canvas, borderRadius: 24, padding: 20, gap: 20, minWidth: 0 },
  heading: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', alignItems: 'center', gap: 14 },
  titleBlock: { gap: 6, flex: 1, minWidth: 180 }, eyebrow: { color: c.cyan, fontSize: 10, fontWeight: '800', letterSpacing: 1.8 },
  title: { color: c.ink, fontSize: 34, lineHeight: 42, fontWeight: '800', letterSpacing: -0.7 },
  subtitle: { color: c.muted, fontSize: 13, lineHeight: 20 },
  toolbar: { gap: 12, flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between' },
  interfaceSummary: { gap: 4 },
  modeSwitch: { flexDirection: 'row', backgroundColor: c.inset, borderRadius: 12, padding: 4, borderWidth: 1, borderColor: c.line },
  mode: { minHeight: 44, paddingHorizontal: 16, justifyContent: 'center', borderRadius: 8 },
  modeSelected: { backgroundColor: c.selected }, modeText: { color: c.muted, fontSize: 12, fontWeight: '700' }, modeTextSelected: { color: c.teal },
  buttons: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  button: { minHeight: 44, paddingVertical: 10, paddingHorizontal: 13, borderRadius: 10, borderColor: c.line, borderWidth: 1, justifyContent: 'center', backgroundColor: c.panel },
  buttonText: { color: c.ink, fontSize: 12, fontWeight: '700' }, primaryButton: { backgroundColor: c.teal, borderColor: c.teal },
  primaryButtonText: { color: c.white }, stopButton: { backgroundColor: c.paleDanger, borderColor: c.danger }, stopButtonText: { color: c.danger }, disabled: { opacity: 0.4 },
  statusCard: { gap: 9, borderLeftWidth: 2, borderLeftColor: c.line, paddingLeft: 14 },
  statusLine: { flexDirection: 'row', flexWrap: 'wrap', gap: 8, alignItems: 'center' }, dot: { width: 6, height: 6, borderRadius: 3 },
  statusLabel: { color: c.teal, fontSize: 10, fontWeight: '800', letterSpacing: 1, flexShrink: 1 },
  count: { color: c.muted, fontSize: 11, fontVariant: ['tabular-nums'] }, stage: { color: c.ink, fontSize: 14, fontWeight: '600', lineHeight: 21 },
  detail: { color: c.muted, fontSize: 11, lineHeight: 17 }, error: { color: c.danger, fontSize: 12, lineHeight: 18 },
  controls: { gap: 14, padding: 14, backgroundColor: c.panel, borderRadius: 16 },
  controlTitle: { color: c.ink, fontSize: 17, fontWeight: '700' }, controlBody: { color: c.muted, fontSize: 12, lineHeight: 18 },
  metrics: { flexDirection: 'row', flexWrap: 'wrap', gap: 10 },
  metric: { flex: 1, minWidth: 170, backgroundColor: c.panel, padding: 17, borderRadius: 14, gap: 10 },
  metricLabel: { color: c.muted, fontSize: 10, fontWeight: '800', letterSpacing: 1.1 },
  metricValue: { fontSize: 25, fontWeight: '700', fontVariant: ['tabular-nums'] },
  exchangePanel: { backgroundColor: c.panel, borderWidth: 1, borderColor: c.line, padding: 18, borderRadius: 18, gap: 22 },
  exchangeHeader: { flexDirection: 'row', alignItems: 'center', flexWrap: 'wrap', gap: 12 },
  sectionTitle: { color: c.ink, fontSize: 19, fontWeight: '700' }, pauseNote: { color: c.amber, fontSize: 12, lineHeight: 18 },
  playbackEvent: { minHeight: 164 },
  lesson: { gap: 10 }, lessonExplanation: { backgroundColor: c.inset, borderRadius: 12, padding: 14, gap: 8 },
  lessonTitle: { color: c.cyan, fontSize: 13, fontWeight: '700', lineHeight: 20 }, lessonBody: { color: c.ink, fontSize: 12, lineHeight: 20 },
  exchangeGrid: { gap: 28 }, exchangeWide: { flexDirection: 'row', alignItems: 'flex-start' },
  diagramColumn: { minWidth: 0 }, diagramWide: { flex: 1 }, timestampsColumn: { minWidth: 0 }, timestampsWide: { flex: 0.8, maxWidth: 420 },
  trendsHeading: { gap: 7, paddingTop: 4 },
});
