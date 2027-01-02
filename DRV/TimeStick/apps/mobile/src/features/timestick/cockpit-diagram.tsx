import { useEffect, useRef, useState } from 'react';
import { AccessibilityInfo, AppState, StyleSheet, useWindowDimensions, View } from 'react-native';
import Animated, { cancelAnimation, Easing, ReduceMotion, useAnimatedProps, useSharedValue, withTiming } from 'react-native-reanimated';
import Svg, { Circle, G, Line, Path, Rect, Text as SvgText } from 'react-native-svg';
import { Text } from '@/components/text';
import { palette } from '@/theme/tokens';
import { formatPTPTimestamp, type CockpitExchange } from './cockpit-data';
import { arrowLabelAngle, messageMotion, MessagePlayback, type MotionMessage, type PlaybackMessage, type PlaybackSummary } from './cockpit-motion';

export const cockpitColors = {
  canvas: palette.canvas, panel: palette.surface, inset: palette.canvas, line: palette.line,
  ink: palette.ink, muted: palette.muted, teal: palette.teal, cyan: palette.navy, amber: palette.burgundy,
  white: palette.white, selected: palette.paleMint, danger: palette.danger, paleDanger: palette.paleCoral,
};
export type CockpitPlaybackPhase = 0 | 1 | 2 | 3;

const AnimatedCircle = Animated.createAnimatedComponent(Circle);
const AnimatedLine = Animated.createAnimatedComponent(Line);

interface ActivePulse { message: PlaybackMessage; duration: number; serial: number }
const noMessages: readonly PlaybackMessage[] = [];

/** Message onset intervals come from supplied observations, never the quartet. */
export function CockpitDiagram({ exchange, source, phase = null, animate = false, replayToken, identityKey = '',
  messages = noMessages, playbackRate = 0.25, completedOnly = false, onPlaybackEvent, onPlaybackSummary }: {
  exchange: CockpitExchange | null; source: 'hardware' | 'simulation'; phase?: CockpitPlaybackPhase | null;
  animate?: boolean; replayToken?: number | string; identityKey?: string;
  messages?: readonly PlaybackMessage[]; playbackRate?: number; completedOnly?: boolean;
  onPlaybackEvent?: (message: PlaybackMessage | null) => void;
  onPlaybackSummary?: (summary: PlaybackSummary) => void;
}) {
  const { width: windowWidth } = useWindowDimensions();
  const [width, setWidth] = useState(Math.min(520, Math.max(280, windowWidth - 72)));
  const [reducedMotion, setReducedMotion] = useState(true);
  const [foreground, setForeground] = useState(AppState.currentState === 'active');
  const [pulses, setPulses] = useState<ActivePulse[]>([]);
  const runtime = useRef<MessagePlayback | null>(null);
  const callbacks = useRef({ onPlaybackEvent, onPlaybackSummary });
  useEffect(() => { callbacks.current = { onPlaybackEvent, onPlaybackSummary }; }, [onPlaybackEvent, onPlaybackSummary]);
  useEffect(() => {
    let mounted = true, changed = false;
    const preference = AccessibilityInfo.addEventListener('reduceMotionChanged', (enabled) => {
      changed = true;
      if (mounted) setReducedMotion(enabled);
    });
    const application = AppState.addEventListener('change', (state) => setForeground(state === 'active'));
    void AccessibilityInfo.isReduceMotionEnabled().then((enabled) => {
      if (mounted && !changed) setReducedMotion(enabled);
    }, () => { /* An unknown preference keeps motion disabled. */ });
    return () => { mounted = false; preference.remove(); application.remove(); };
  }, []);
  useEffect(() => {
    let mounted = true;
    const playback = new MessagePlayback({ now: () => performance.now(),
      after: (callback, milliseconds) => setTimeout(callback, milliseconds),
      cancel: (handle) => clearTimeout(handle as ReturnType<typeof setTimeout>) }, {
      start: (message, duration, serial) => { if (mounted) setPulses((current) => [...current, { message, duration, serial }]); },
      finish: (serial) => { if (mounted) setPulses((current) => current.filter((pulse) => pulse.serial !== serial)); },
      clear: () => { if (mounted) setPulses([]); },
      event: (message) => callbacks.current.onPlaybackEvent?.(message),
      summary: (summary) => callbacks.current.onPlaybackSummary?.(summary),
    });
    runtime.current = playback;
    return () => { mounted = false; runtime.current = null; playback.dispose(); };
  }, []);
  useEffect(() => {
    runtime.current?.update({ messages, source, identityKey, animate, replayToken, phase, reducedMotion, foreground, playbackRate });
  }, [messages, source, identityKey, animate, replayToken, phase, reducedMotion, foreground, playbackRate]);
  const hasMessages = messages.length > 0;
  const hasTrace = exchange !== null || hasMessages;
  const observed = (kind: MotionMessage) => messages.some((message) => message.kind === kind);
  const left = 44, right = width - 44;
  const middle = width / 2;
  const emphasis = (step: CockpitPlaybackPhase) => phase === null || phase === step ? 1 : 0.18;
  return <View style={styles.diagram} onLayout={(event) => setWidth(Math.max(240, event.nativeEvent.layout.width))}>
    <View style={styles.roles}>
      <View><Text style={styles.role}>GRANDMASTER</Text><Text style={styles.roleDetail}>Reference clock</Text></View>
      <View><Text style={[styles.role, styles.alignRight]}>FOLLOWER</Text><Text style={[styles.roleDetail, styles.alignRight]}>{source === 'hardware' ? 'Time Stick PHC' : 'Model clock'}</Text></View>
    </View>
    <View accessible accessibilityLabel={exchange
      ? `${source === 'hardware' ? 'Recorded' : 'Visual Rep. of a simulated'} completed exchange. T1 ${exchange.t1}; T2 ${exchange.t2}; T3 ${exchange.t3}; T4 ${exchange.t4}. ${source === 'hardware' ? 'Follow Up animates only when an actual observed message is supplied.' : 'All timestamps are constructed from simulation.'} Motion follows supplied message observations, not measured transit timing. Diagram is not to scale.`
      : hasMessages ? 'Observed messages available without a completed timestamp quartet. Motion follows scaled retrieval-completion intervals, not measured transit time.' : 'No timestamp quartet or observed messages available. No packet traces are drawn.'}>
      <Svg width="100%" height={348} viewBox={`0 0 ${width} 348`} accessibilityElementsHidden>
        {[left, right].map((x) => <Line key={x} x1={x} x2={x} y1={14} y2={328} stroke={cockpitColors.line} strokeWidth={2} />)}
        {[left, right].map((x) => <Path key={x} d={`M ${x - 5} 320 L ${x} 330 L ${x + 5} 320`} fill="none" stroke={cockpitColors.muted} strokeWidth={1.5} />)}
        {[50, 110, 170, 230, 290].map((y) => <Line key={y} x1={left - 4} x2={left + 4} y1={y} y2={y} stroke={cockpitColors.line} />)}
        {[50, 110, 170, 230, 290].map((y) => <Line key={y} x1={right - 4} x2={right + 4} y1={y} y2={y} stroke={cockpitColors.line} />)}
        {hasTrace ? <>
          {exchange || observed('sync') ? <G opacity={emphasis(0)}><Arrow x1={left} y1={58} x2={right} y2={94} color={cockpitColors.teal} label="Sync" /></G> : null}
          {exchange ? <G opacity={phase === 1 ? 1 : emphasis(0)}><Stamp x={left} y={58} label="T1" align="left" color={cockpitColors.teal} /></G> : null}
          {exchange ? <G opacity={emphasis(0)}><Stamp x={right} y={94} label="T2" align="right" color={cockpitColors.teal} /></G> : null}
          {observed('followUp') || (exchange && (source === 'simulation' || phase === 1)) ? <G opacity={emphasis(1)}><Arrow x1={left} y1={133} x2={right} y2={153} color={cockpitColors.cyan} label="Follow_Up" subtitle="Two-step only" dashed /></G> : null}
          {exchange || observed('delayRequest') ? <G opacity={emphasis(2)}><Arrow x1={right} y1={215} x2={left} y2={249} color={cockpitColors.amber} label="Delay_Req" /></G> : null}
          {exchange ? <G opacity={emphasis(2)}><Stamp x={right} y={215} label="T3" align="right" color={cockpitColors.amber} /></G> : null}
          {exchange ? <G opacity={phase === 3 ? 1 : emphasis(2)}><Stamp x={left} y={249} label="T4" align="left" color={cockpitColors.amber} /></G> : null}
          {exchange || observed('delayResponse') ? <G opacity={emphasis(3)}><Arrow x1={left} y1={286} x2={right} y2={304} color={cockpitColors.amber} label="Delay_Resp" dashed /></G> : null}
          {phase === null ? pulses.map((pulse) => {
            const geometry: Record<MotionMessage, { x1: number; y1: number; x2: number; y2: number; color: string }> = {
              sync: { x1: left, y1: 58, x2: right, y2: 94, color: cockpitColors.teal },
              followUp: { x1: left, y1: 133, x2: right, y2: 153, color: cockpitColors.cyan },
              delayRequest: { x1: right, y1: 215, x2: left, y2: 249, color: cockpitColors.amber },
              delayResponse: { x1: left, y1: 286, x2: right, y2: 304, color: cockpitColors.amber },
            };
            return <MessagePulse key={pulse.serial} {...geometry[pulse.message.kind]} duration={pulse.duration} />;
          }) : null}
        </> : <>
          <Rect x={middle - 89} y={135} width={178} height={68} rx={14} fill={cockpitColors.inset} />
          <SvgText x={middle} y={163} textAnchor="middle" fontSize={13} fill={cockpitColors.ink}>Waiting for an exchange</SvgText>
          <SvgText x={middle} y={185} textAnchor="middle" fontSize={11} fill={cockpitColors.muted}>No timestamps recorded</SvgText>
        </>}
      </Svg>
    </View>
    {completedOnly ? <Text style={styles.note}>Completed hardware exchange. Message positions are schematic. Individual message observation times are not included in this telemetry, so no packet animation is fabricated.</Text> : <><Text style={styles.note}>Time runs downward on each clock. Positions are schematic; the two axes do not share a time scale. Particle flight is visual. Message starts follow scaled observation intervals, not measured network transit.</Text>
    {hasTrace ? <Text style={styles.note}>{source === 'hardware'
      ? 'Two-step only: Follow_Up moves only for an observed Follow_Up message. Hardware spacing uses local event-retrieval completion times, not physical arrival times. Delay_Resp carries T4; arrows do not prove sample acceptance.'
      : 'Visual Rep. uses a constructed message schedule, including illustrative Follow_Up. Simulated quartet from rounded offset and delay, an arbitrary epoch and a 1 ms turnaround. No packets or service acknowledgements were observed.'}</Text> : null}</>}
  </View>;
}

function MessagePulse({ duration, x1, y1, x2, y2, color }: {
  duration: number; x1: number; y1: number; x2: number; y2: number; color: string;
}) {
  const progress = useSharedValue(0);
  useEffect(() => {
    progress.set(0);
    progress.set(withTiming(1, { duration, easing: Easing.linear, reduceMotion: ReduceMotion.System }));
    return () => { cancelAnimation(progress); progress.set(1); };
  }, [duration, progress]);
  const trail = useAnimatedProps(() => {
    const p = messageMotion(progress.value);
    return { x1: x1 + (x2 - x1) * p.tail, y1: y1 + (y2 - y1) * p.tail,
      x2: x1 + (x2 - x1) * p.fraction, y2: y1 + (y2 - y1) * p.fraction, opacity: p.opacity * 0.28 };
  });
  const halo = useAnimatedProps(() => {
    const p = messageMotion(progress.value);
    return { cx: x1 + (x2 - x1) * p.fraction, cy: y1 + (y2 - y1) * p.fraction, opacity: p.opacity * 0.22 };
  });
  const dot = useAnimatedProps(() => {
    const p = messageMotion(progress.value);
    return { cx: x1 + (x2 - x1) * p.fraction, cy: y1 + (y2 - y1) * p.fraction, opacity: p.opacity };
  });
  return <G>
    <AnimatedLine animatedProps={trail} stroke={color} strokeWidth={7} strokeLinecap="round" />
    <AnimatedCircle animatedProps={halo} r={8} fill={color} />
    <AnimatedCircle animatedProps={dot} r={3} fill={cockpitColors.ink} />
  </G>;
}

function Arrow({ x1, y1, x2, y2, label, subtitle, color, dashed = false }: {
  x1: number; y1: number; x2: number; y2: number; label: string; subtitle?: string; color: string; dashed?: boolean;
}) {
  const angle = Math.atan2(y2 - y1, x2 - x1);
  const head = [angle + 0.45, angle - 0.45].map((a) => [x2 - 9 * Math.cos(a), y2 - 9 * Math.sin(a)]);
  const midX = (x1 + x2) / 2, midY = (y1 + y2) / 2;
  const labelWidth = Math.min(Math.abs(x2 - x1) - 12, label.length * 6.05 + 16);
  return <>
    <Line x1={x1} y1={y1} x2={x2} y2={y2} stroke={color} strokeWidth={dashed ? 1.4 : 2}
      strokeDasharray={dashed ? '4 5' : undefined} opacity={dashed ? 0.65 : 1} />
    <Path d={`M ${head[0][0]} ${head[0][1]} L ${x2} ${y2} L ${head[1][0]} ${head[1][1]}`} stroke={color} strokeWidth={1.6} fill="none" />
    <G transform={`rotate(${arrowLabelAngle(x1, y1, x2, y2)} ${midX} ${midY})`}>
      <Rect x={midX - labelWidth / 2} y={midY - 22} width={labelWidth} height={21} rx={5} fill={cockpitColors.panel} />
      <SvgText x={midX} y={midY - 7} textAnchor="middle" fontSize={11} fontWeight="600" fill={color}>{label}</SvgText>
      {subtitle ? <SvgText x={midX} y={midY + 14} textAnchor="middle" fontSize={9} fill={cockpitColors.muted}>{subtitle}</SvgText> : null}
    </G>
  </>;
}

function Stamp({ x, y, label, color, align }: { x: number; y: number; label: string; color: string; align: 'left' | 'right' }) {
  return <>
    <Circle cx={x} cy={y} r={5} fill={cockpitColors.panel} stroke={color} strokeWidth={2} />
    <SvgText x={x + (align === 'left' ? -12 : 12)} y={y + 4} textAnchor={align === 'left' ? 'end' : 'start'}
      fill={color} fontSize={12} fontWeight="700">{label}</SvgText>
  </>;
}

export function CockpitTimestamps({ exchange, source }: { exchange: CockpitExchange | null; source: 'hardware' | 'simulation' }) {
  const rows = [
    { key: 't1', label: 'T1', event: 'Sync transmit', origin: 'Reference-reported', color: cockpitColors.teal },
    { key: 't2', label: 'T2', event: 'Sync receive', origin: 'Local hardware RX', color: cockpitColors.teal },
    { key: 't3', label: 'T3', event: 'Delay_Req transmit', origin: 'Local hardware TX', color: cockpitColors.amber },
    { key: 't4', label: 'T4', event: 'Delay_Req receive', origin: 'Reference-reported', color: cockpitColors.amber },
  ] as const;
  return <View style={styles.timestamps}>
    {rows.map((row) => <View key={row.key} style={styles.timestamp}>
      <View style={styles.timestampHeader}><Text style={[styles.stampLabel, { color: row.color }]}>{row.label}</Text><Text style={styles.stampEvent}>{row.event}</Text></View>
      <Text selectable style={styles.timestampValue}>{formatPTPTimestamp(exchange?.[row.key])}</Text>
      <Text style={styles.origin}>{source === 'simulation' ? 'Visual Rep.' : row.origin}{exchange ? ' · seconds.nanoseconds' : ''}</Text>
    </View>)}
    <Text style={styles.note}>Exact timestamp strings. No conversion to UTC or alignment of the reference and local clock epochs is implied.</Text>
  </View>;
}

const styles = StyleSheet.create({
  diagram: { gap: 9, minWidth: 0 }, roles: { flexDirection: 'row', justifyContent: 'space-between', gap: 20 },
  role: { color: cockpitColors.ink, fontSize: 11, fontWeight: '800', letterSpacing: 1.1 },
  roleDetail: { color: cockpitColors.muted, fontSize: 11, marginTop: 4 }, alignRight: { textAlign: 'right' },
  note: { color: cockpitColors.muted, fontSize: 11, lineHeight: 17 },
  timestamps: { gap: 10 }, timestamp: { padding: 14, backgroundColor: cockpitColors.inset, borderRadius: 12, gap: 8 },
  timestampHeader: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  stampLabel: { fontWeight: '900', fontSize: 15 }, stampEvent: { color: cockpitColors.ink, fontSize: 12, flexShrink: 1 },
  timestampValue: { color: cockpitColors.ink, fontSize: 16, fontWeight: '600', fontVariant: ['tabular-nums'] },
  origin: { color: cockpitColors.muted, fontSize: 10, lineHeight: 15 },
});
