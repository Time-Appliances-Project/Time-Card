import { useId, useMemo, useState } from 'react';
import { Pressable, StyleSheet, useWindowDimensions, View } from 'react-native';
import Svg, { Circle, Defs, G, Line, LinearGradient, Path, Polyline, Rect, Stop, Text as SvgText } from 'react-native-svg';
import { Text } from '@/components/text';
import { ActionButton } from '@/components/forms';
import { palette, radius } from '@/theme/tokens';
import { Choices, labStyles, Metric, ns, Panel } from './components';
import { metricValue, offsetDistribution, plotGeometry, telemetryStatisticsWindow, telemetrySummary, telemetryWindow,
  TelemetryMetric, TelemetrySample, TelemetrySource } from '../../../../../packages/timing-lab/telemetry';

const series = {
  offsetNs: { name: 'Offset', unit: 'ns', color: palette.teal, description: 'Local clock minus reference. Positive means the local clock is ahead.' },
  pathDelayNs: { name: 'Path delay', unit: 'ns', color: palette.navy, description: 'Estimated mean one-way path delay, not round-trip latency.' },
  correctionPpb: { name: 'Frequency', unit: 'ppb', color: palette.burgundy, description: 'Absolute frequency correction. Positive speeds up the local clock.' },
} as const;
const states = { acquiring: palette.navy, locked: palette.teal, holdover: palette.gold, unlocked: palette.danger };
const compact = (n: number) => Math.abs(n) >= 1e6 ? `${(n / 1e6).toFixed(1)}M` :
  Math.abs(n) >= 1e3 ? `${(n / 1e3).toFixed(1)}k` : n.toFixed(Math.abs(n) < 10 ? 1 : 0);

/** Shared native/web monitor. Hardware callers must supply measured samples explicitly. */
export function TelemetryDashboard({ samples, source, running, servoName, lockThresholdNs, reportsLock, recordedLockSeconds }: {
  samples: readonly TelemetrySample[]; source: TelemetrySource; running: boolean; servoName?: string; lockThresholdNs: number;
  reportsLock?: boolean; recordedLockSeconds?: number;
}) {
  const [metric, setMetric] = useState<TelemetryMetric>('offsetNs');
  const [window, setWindow] = useState('120');
  const [frozen, setFrozen] = useState<{ samples: TelemetrySample[]; reportsLock?: boolean; lockSeconds?: number } | null>(null);
  const [selected, setSelected] = useState<number | null>(null);
  const [statisticsMode, setStatisticsMode] = useState<'auto' | 'warmup' | 'full'>('auto');
  const [warmup, setWarmup] = useState('30');
  const { width: windowWidth, fontScale } = useWindowDimensions();
  const [width, setWidth] = useState(windowWidth);
  // Use the actual panel width after layout, including split windows and sidebars.
  const wide = width >= 1000 * Math.max(1, fontScale);
  const metrics = wide ? (Object.keys(series) as TelemetryMetric[]) : [metric];
  const run = frozen?.samples ?? samples;
  const lockSeconds = frozen ? frozen.lockSeconds : recordedLockSeconds;
  const evaluateLock = source === 'simulation' || (frozen ? frozen.reportsLock : reportsLock) || lockSeconds !== undefined;
  const visible = useMemo(() => telemetryWindow(run, window === 'all' ? null : Number(window)), [run, window]);
  const statistics = useMemo(() => telemetryStatisticsWindow(visible, run, statisticsMode, Number(warmup),
    evaluateLock ? { firstSeconds: lockSeconds } : undefined), [visible, run, statisticsMode, warmup, lockSeconds, evaluateLock]);
  const stats = useMemo(() => telemetrySummary(statistics.samples), [statistics]);
  const histogram = useMemo(() => offsetDistribution(statistics.samples), [statistics]);
  const statisticsDetail = statistics.basis === 'lock' ? 'From first reported servo lock.'
    : statistics.basis === 'waiting' ? 'Waiting for the servo to report lock.'
    : statistics.basis === 'warmup' ? `After ${warmup} s from the first exchange.` : 'All samples in the visible window.';
  const activeIndex = selected === null ? visible.length - 1 : Math.min(selected, visible.length - 1);
  const active = visible[activeIndex];
  const resume = () => { setFrozen(null); setSelected(null); };
  const pause = () => setFrozen({ samples: [...samples], reportsLock, lockSeconds: recordedLockSeconds });
  function selectAt(fraction: number) {
    if (!visible.length) return;
    const start = visible[0].seconds;
    const time = start + Math.max(0, Math.min(1, fraction)) * (visible[visible.length - 1].seconds - start);
    let index = 0;
    visible.forEach((sample, i) => { if (Math.abs(sample.seconds - time) < Math.abs(visible[index].seconds - time)) index = i; });
    if (!frozen) pause();
    setSelected(index);
  }
  return <>
    <View style={styles.scope} onLayout={(event) => setWidth(event.nativeEvent.layout.width)}>
      <View style={labStyles.row}>
        <Text style={styles.eyebrow}>{source === 'simulation' ? 'SIMULATED RUN' : 'HARDWARE MEASUREMENTS'}{servoName ? ` · ${servoName}` : ''}</Text>
        <Text style={styles.live}>{frozen ? 'PAUSED VIEW' : running ? 'LIVE' : 'STOPPED'}</Text>
      </View>
      <Text style={styles.caption}>{source === 'simulation' ? 'Synthetic samples from the simulation. These are not device measurements.'
        : evaluateLock ? 'Measurements from hardware timestamps. The app servo reports lock using its configured offset threshold. Timing accuracy is unverified.'
        : 'Measurements from hardware timestamps. Servo lock, synchronization and timing accuracy have not been verified.'}</Text>
      {!wide ? <View style={styles.tabs}>
        {(Object.keys(series) as TelemetryMetric[]).map((key) => <Pressable key={key} accessibilityRole="button"
          accessibilityState={{ selected: metric === key }} onPress={() => setMetric(key)}
          style={[styles.tab, metric === key && styles.tabActive]}>
          <Text style={[styles.tabText, metric === key && { color: series[key].color }]}>{series[key].name}</Text>
        </Pressable>)}
      </View> : null}
      <View style={[labStyles.row, styles.controls]}>
        <Text style={[styles.caption, styles.selectedTime]}>{active ? `t = ${active.seconds.toFixed(3)} s · ${source === 'hardware' ? 'recorded exchange' : active.state}${!active.accepted ? ' · no accepted offset' : ''}` : 'Waiting for a timing session'}</Text>
        {samples.length ? <Pressable accessibilityRole="button" accessibilityLabel={frozen ? 'Resume live graph' : 'Pause graph without stopping the servo'}
          onPress={() => frozen ? resume() : pause()} style={styles.pause}>
          <Text style={styles.tabText}>{frozen ? 'Resume' : 'Pause view'}</Text>
        </Pressable> : null}
      </View>
      <View style={wide ? styles.chartRow : undefined}>
        {metrics.map((key) => <MetricChart key={key} metric={key} source={source} visible={visible}
          activeIndex={activeIndex} lockThresholdNs={lockThresholdNs} wide={wide} onSelect={selectAt}
          onStep={(direction) => {
            if (!visible.length) return;
            if (!frozen) pause();
            setSelected(Math.max(0, Math.min(visible.length - 1, activeIndex + direction)));
          }} />)}
      </View>
      {source === 'simulation' ? <View style={styles.legend}>{Object.entries(states).map(([state, color]) => <View key={state} style={styles.legendItem}>
        <View style={[styles.dot, { backgroundColor: color }]} /><Text style={styles.caption}>{state}</Text>
      </View>)}</View> : null}
      <Text style={styles.caption}>Select a trace to inspect the same sample across charts. Missing and rejected measurements appear as gaps. Pausing the view keeps the servo running.</Text>
      {wide || metric !== 'offsetNs' ? <Text style={styles.caption}>Vertical scale fits this window to reveal variation. Read the axis labels when comparing runs.</Text> : null}
      {(wide || metric === 'offsetNs') && lockThresholdNs > 0 ? <Text style={styles.caption}>Shaded band: configured lock threshold ±{ns(lockThresholdNs)}. This is a control threshold, not an accuracy guarantee.</Text> : null}
    </View>
    <Choices label="Visible time window" value={window} values={[{ value: '30', label: '30 s' }, { value: '120', label: '120 s' }, { value: 'all', label: 'Retained run' }]}
      onChange={(value) => { setWindow(value); setSelected(null); }} />
    {!visible.length ? <Text style={labStyles.body}>{source === 'hardware' ?
      'Hardware graphs will populate after a timestamped PTP session is available. No device offset or path delay has been measured yet.' :
      'Start a simulation from Device to explore the graphs. Every value in this view is synthetic.'}</Text> : null}
    <Panel title="Stability in this window" detail={`${statisticsDetail} ${stats?.accepted ?? 0} accepted offsets · ${stats?.missingOrRejected ?? statistics.samples.length} missing or rejected.`}>
      <Choices label="Statistics start" value={statisticsMode} onChange={setStatisticsMode}
        values={[{ value: 'auto', label: 'Lock or warm-up' }, { value: 'warmup', label: 'After warm-up' }, { value: 'full', label: 'Full window' }]} />
      {statistics.basis === 'warmup' ? <Choices label="Warm-up duration" value={warmup} onChange={setWarmup}
        values={[{ value: '10', label: '10 s' }, { value: '30', label: '30 s' }, { value: '60', label: '60 s' }, { value: '120', label: '120 s' }]} /> : null}
      {visible.length > 0 && statistics.samples.length === 0 ? <Text style={styles.caption}>No samples in the selected statistics window yet.</Text> : null}
      <View style={labStyles.wrap}><Metric label="Offset RMS" value={ns(stats?.rmsNs)} /><Metric label="95th percentile |offset|" value={ns(stats?.p95Ns)} /></View>
      <View style={labStyles.wrap}><Metric label="Offset standard deviation" value={ns(stats?.stddevNs)} /><Metric label="Mean offset" value={ns(stats?.meanNs)} /></View>
      <View style={labStyles.wrap}><Metric label="Peak |offset|" value={ns(stats?.peakNs)} /><Metric label="Locked sample coverage" value={source === 'hardware' ? 'Not evaluated' : stats ? `${stats.lockedPercent.toFixed(1)}%` : 'No samples'} /></View>
    </Panel>
    <Panel title="Offset distribution" detail="Uses the same samples as the stability statistics.">
      <View accessibilityLabel={`${source} offset histogram, ${histogram.count} accepted samples, from minus ${histogram.limit} to plus ${histogram.limit} nanoseconds.`}>
        <Svg width="100%" height={130} viewBox="0 0 360 130">
          {histogram.count ? histogram.counts.map((count, i) => <Rect key={i} x={12 + i * 21} y={100 - count / histogram.maximum * 88}
            width={17} height={count / histogram.maximum * 88} rx={3} fill={palette.teal} opacity={.45 + .55 * count / histogram.maximum} />) : null}
          <Line x1={180} x2={180} y1={5} y2={104} stroke={palette.muted} strokeDasharray="3 3" />
          <SvgText x={12} y={122} fill={palette.muted} fontSize={10}>−{compact(histogram.limit)} ns</SvgText>
          <SvgText x={180} y={122} textAnchor="middle" fill={palette.muted} fontSize={10}>0</SvgText>
          <SvgText x={348} y={122} textAnchor="end" fill={palette.muted} fontSize={10}>+{compact(histogram.limit)} ns</SvgText>
        </Svg>
      </View>
      {!histogram.count ? <Text style={labStyles.body}>No accepted offsets to summarize.</Text> : null}
    </Panel>
    {frozen ? <ActionButton label="Return to live graphs" kind="secondary" onPress={resume} /> : null}
  </>;
}

function MetricChart({ metric, source, visible, activeIndex, lockThresholdNs, wide, onSelect, onStep }: {
  metric: TelemetryMetric; source: TelemetrySource; visible: readonly TelemetrySample[];
  activeIndex: number; lockThresholdNs: number; wide: boolean;
  onSelect: (fraction: number) => void; onStep: (direction: number) => void;
}) {
  const [width, setWidth] = useState(324);
  const fillId = `timing-${useId().replace(/[^a-zA-Z0-9_-]/g, '')}`;
  const plot = useMemo(() => plotGeometry(visible, metric), [visible, metric]);
  const active = visible[activeIndex];
  const value = active ? metricValue(active, metric) : null;
  const style = series[metric];
  const ticks = [plot.max, (plot.max + plot.min) / 2, plot.min];
  return <View style={[styles.chart, wide && styles.wideChart]}>
    {wide ? <Text accessibilityRole="header" style={[styles.chartTitle, { color: style.color }]}>{style.name}</Text> : null}
    <Text selectable style={[styles.reading, wide && styles.wideReading, { color: style.color }]}>
      {value === null ? 'No sample' : value.toLocaleString(undefined, { maximumFractionDigits: 2 })}
      {value !== null ? <Text style={styles.unit}> {style.unit}</Text> : null}
    </Text>
    <Text style={[styles.caption, wide && styles.wideDescription]}>{style.description}</Text>
    <View onLayout={(event) => setWidth(Math.max(1, event.nativeEvent.layout.width))}>
      <Pressable accessibilityRole="adjustable" accessibilityLabel={`${source} ${style.name} graph. ${visible.length} samples. ${value === null ? 'No current measurement.' : `Selected ${value} ${style.unit}.`}`}
        accessibilityValue={{ min: 0, max: Math.max(0, visible.length - 1), now: Math.max(0, activeIndex),
          text: value === null ? 'No sample' : `${value.toFixed(2)} ${style.unit}` }}
        accessibilityActions={[{ name: 'increment' }, { name: 'decrement' }]}
        onAccessibilityAction={(event) => onStep(event.nativeEvent.actionName === 'increment' ? 1 : -1)}
        onPress={(event) => onSelect((event.nativeEvent.locationX / width * 360 - 58) / 288)}>
        <Svg width="100%" height={width * 220 / 360} viewBox="0 0 360 220">
          <Defs><LinearGradient id={fillId} x1="0" y1="0" x2="0" y2="1">
            <Stop offset="0" stopColor={style.color} stopOpacity=".2" /><Stop offset="1" stopColor={style.color} stopOpacity="0" />
          </LinearGradient></Defs>
          {metric === 'offsetNs' && lockThresholdNs > 0 && visible.length ? <Rect x={58}
            y={plot.y(Math.min(plot.max, lockThresholdNs))} width={288}
            height={Math.max(0, plot.y(Math.max(plot.min, -lockThresholdNs)) - plot.y(Math.min(plot.max, lockThresholdNs)))}
            fill={palette.paleMint} /> : null}
          {ticks.map((tick, i) => <ViewlessGrid key={i} y={plot.y(tick)} label={compact(tick)} />)}
          {plot.min <= 0 && plot.max >= 0 ? <Line x1={58} x2={346} y1={plot.y(0)} y2={plot.y(0)} stroke={palette.muted} strokeDasharray="3 4" opacity=".5" /> : null}
          {plot.segments.map((segment, i) => {
            const points = segment.map((p) => `${p.x},${p.y}`).join(' ');
            return segment.length === 1 ? <Circle key={i} cx={segment[0].x} cy={segment[0].y} r={3} fill={style.color} /> :
              <G key={i}>
                <Path d={`M ${segment[0].x} 172 L ${points.replaceAll(' ', ' L ')} L ${segment.at(-1)!.x} 172 Z`} fill={`url(#${fillId})`} />
                <Polyline points={points} fill="none" stroke={style.color} strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />
              </G>;
          })}
          {visible.map((sample, i) => <Rect key={i} x={plot.x(sample.seconds)} y={183}
            width={Math.max(1, (i + 1 < visible.length ? plot.x(visible[i + 1].seconds) : 346) - plot.x(sample.seconds))}
            height={5} rx={1} fill={states[sample.state]} />)}
          {active && value !== null ? <>
            <Line x1={plot.x(active.seconds)} x2={plot.x(active.seconds)} y1={18} y2={172} stroke={style.color} opacity=".4" />
            <Circle cx={plot.x(active.seconds)} cy={plot.y(value)} r={4} fill={style.color} stroke={palette.surface} strokeWidth={2} />
          </> : null}
          <SvgText x={58} y={210} fontSize={10} fill={palette.muted}>{compact(plot.start)} s</SvgText>
          <SvgText x={346} y={210} textAnchor="end" fontSize={10} fill={palette.muted}>{compact(plot.end)} s</SvgText>
        </Svg>
      </Pressable>
    </View>
  </View>;
}

function ViewlessGrid({ y, label }: { y: number; label: string }) {
  return <>
    <Line x1={58} x2={346} y1={y} y2={y} stroke={palette.line} strokeDasharray="2 5" />
    <SvgText x={50} y={y + 3} textAnchor="end" fill={palette.muted} fontSize={10}>{label}</SvgText>
  </>;
}

const styles = StyleSheet.create({
  scope: { backgroundColor: palette.surface, borderColor: palette.line, borderWidth: 1, borderRadius: radius.lg, padding: 18, gap: 14 },
  eyebrow: { color: palette.teal, fontSize: 10, fontWeight: '800', letterSpacing: 1, flexShrink: 1 },
  live: { color: palette.teal, backgroundColor: palette.paleMint, borderRadius: radius.pill, paddingHorizontal: 8, paddingVertical: 4, fontSize: 10, fontWeight: '800' },
  controls: { flexWrap: 'wrap' }, selectedTime: { flex: 1, minWidth: 180 },
  chartRow: { flexDirection: 'row', gap: 20, alignItems: 'stretch' },
  chart: { gap: 10, minWidth: 0 }, wideChart: { flex: 1 },
  chartTitle: { fontSize: 15, fontWeight: '800' }, wideReading: { fontSize: 28 },
  wideDescription: { minHeight: 51 },
  tabs: { flexDirection: 'row', gap: 6, backgroundColor: palette.canvas, borderRadius: 12, padding: 4 },
  tab: { flex: 1, minHeight: 44, justifyContent: 'center', alignItems: 'center', borderRadius: 9 },
  tabActive: { backgroundColor: palette.paleMint }, tabText: { color: palette.ink, fontSize: 13, fontWeight: '700' },
  reading: { fontSize: 33, fontWeight: '800', fontVariant: ['tabular-nums'] },
  unit: { color: palette.muted, fontSize: 15 }, caption: { color: palette.muted, fontSize: 11, lineHeight: 17 },
  pause: { backgroundColor: palette.surface, minHeight: 44, paddingHorizontal: 12, justifyContent: 'center', borderColor: palette.line, borderWidth: 1, borderRadius: 10 },
  legend: { flexDirection: 'row', flexWrap: 'wrap', gap: 12 }, legendItem: { flexDirection: 'row', alignItems: 'center', gap: 5 },
  dot: { width: 6, height: 6, borderRadius: 3 },
});
