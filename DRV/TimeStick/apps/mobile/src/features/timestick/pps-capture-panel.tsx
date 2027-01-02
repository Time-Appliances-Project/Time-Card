import { useRef, useState } from 'react';
import { Platform, ScrollView, StyleSheet, View, type NativeScrollEvent, type NativeSyntheticEvent } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { palette, radius } from '@/theme/tokens';
import { nearPPSHalfSecond, ppsPhaseComparison, ppsPhaseNs } from '../../../../../packages/timestick-client/pps-phase';
import type { MIDITimingRecord } from '../../../../../packages/timestick-client/types';
import { Metric, Numeric, Panel, labStyles as s, ns } from './components';
import { midiStamp } from './midi-data';
import type { PPSCaptureController } from './use-pps-capture';

export function PPSCapturePanel({ capture, inputActive, exchanges }: {
  capture: PPSCaptureController; inputActive: boolean; exchanges?: readonly MIDITimingRecord[];
}) {
  const { live, captureGeneration, busy, message } = capture;
  const scroll = useRef<ScrollView>(null);
  const atBottom = useRef(true);
  const [paused, setPaused] = useState(false);
  const [inputOffset, setInputOffset] = useState(0);
  const previousScroll = useRef<{ height: number; offset: number } | null>(null);
  const rows = live?.samples.slice(-120) ?? [];
  const validOffset = Number.isSafeInteger(inputOffset) && Math.abs(inputOffset) <= 500_000_000;
  const comparison = live && validOffset ? ppsPhaseComparison(live, inputOffset, captureGeneration, exchanges) : null;

  function onScroll({ nativeEvent }: NativeSyntheticEvent<NativeScrollEvent>) {
    const { contentSize, contentOffset, layoutMeasurement } = nativeEvent;
    const previous = previousScroll.current;
    previousScroll.current = { height: contentSize.height, offset: contentOffset.y };
    if (atBottom.current && previous && contentSize.height > previous.height && Math.abs(contentOffset.y - previous.offset) < 1) return;
    atBottom.current = contentSize.height - layoutMeasurement.height - contentOffset.y <= 24;
  }
  function followLatest() {
    if (!paused) {
      setPaused(true);
    } else {
      setPaused(false);
      atBottom.current = true;
      scroll.current?.scrollToEnd({ animated: true });
    }
  }

  return <Panel title="PPS input timestamps" detail="Hardware clock seconds and nanoseconds">
    <Text style={s.body}>{inputActive ? 'Capturing input edges' : rows.length ? 'Capture stopped' : 'Apply PPS Input to begin'}
      {live?.samples.length ? ` · ${live.samples.length.toLocaleString()} retained` : ''}</Text>
    {!!live?.missed && <Text style={s.body}>{live.missed.toLocaleString()} pulse timestamps missed.</Text>}
    {!!live?.omitted && <Text style={s.body}>{live.omitted.toLocaleString()} older timestamps were removed from the live capture.</Text>}
    <Numeric label="Input offset (ns)" value={inputOffset} onChange={setInputOffset}
      hint="Phase is relative to the nearest whole second. Enter a negative offset to subtract a known input delay." />
    {!validOffset ? <Text accessibilityLiveRegion="polite" style={s.body}>Enter a whole number from −500,000,000 to 500,000,000 ns.</Text> : null}
    <View style={s.wrap}>
      <Metric label="Latest PPS phase" value={ns(comparison?.latestNs)} />
      <Metric label="Mean PPS phase" value={ns(comparison?.meanNs)} />
      <Metric label="RMS PPS phase" value={ns(comparison?.rmsNs)} />
      <Metric label="Mean PTP offset" value={ns(comparison?.ptp?.meanNs)} />
      <Metric label="RMS PTP offset" value={ns(comparison?.ptp?.rmsNs)} />
    </View>
    {comparison ? <Text style={s.body}>
      {comparison.pulses.toLocaleString()} PPS {comparison.pulses === 1 ? 'edge' : 'edges'} in the last 30 seconds
      {comparison.ptp ? ` · ${comparison.ptp.accepted.toLocaleString()} overlapping PTP exchanges`
        : comparison.discontinuity ? ' · Waiting for an uninterrupted clock window' : ' · No overlapping PTP follower exchanges'}
    </Text> : null}
    {inputActive && validOffset && inputOffset === 0 && nearPPSHalfSecond(rows) ?
      <Text style={s.body}>Recent edges are about half a second out of phase. Try the other capture edge.</Text> : null}
    <ScrollView ref={scroll} style={styles.log} nestedScrollEnabled
      onScroll={onScroll} scrollEventThrottle={16}
      onContentSizeChange={() => { if (!paused && atBottom.current) scroll.current?.scrollToEnd({ animated: false }); }}>
      <Text selectable style={styles.timestamps}>{rows.map(row => {
        const stamp = `#${row.pulse}  ${midiStamp(row)}`;
        return validOffset ? `${stamp}  ·  phase ${ns(ppsPhaseNs(row.nanoseconds, inputOffset))}` : stamp;
      }).join('\n') ||
        (inputActive ? 'Waiting for the first PPS edge.' : 'No input timestamps yet.')}</Text>
    </ScrollView>
    <View style={s.wrap}>
      <ActionButton kind="secondary" label={paused ? 'Follow latest' : 'Pause scrolling'} disabled={!rows.length} onPress={followLatest} />
      <ActionButton kind="secondary" label="Save capture" disabled={!rows.length || busy} onPress={capture.save} />
      <ActionButton kind="secondary" label="Export CSV" disabled={!rows.length || busy} onPress={() => { if (live) capture.exportCSV(live); }} />
    </View>
    {message ? <Text accessibilityLiveRegion="polite" style={s.body}>{message}</Text> : null}
  </Panel>;
}

export function SavedPPSCaptures({ capture }: { capture: PPSCaptureController }) {
  return <Panel title="Saved PPS captures">
    {capture.message ? <Text accessibilityLiveRegion="polite" style={s.body}>{capture.message}</Text> : null}
    {capture.saved.length === 0 ? <Text style={s.body}>Save a capture from PPS settings to see it here.</Text> : null}
    {capture.saved.map(recording => <View key={recording.id} style={s.divider}>
      <Text style={s.strong}>{new Date(recording.savedAt).toLocaleString()}</Text>
      <Text selectable style={s.body}>{recording.samples.length.toLocaleString()} timestamps · {recording.mac} · {recording.connector === 'ufl' ? 'U.FL' : 'GNSS header'}</Text>
      <ActionButton kind="secondary" label="Export PPS CSV" disabled={capture.busy} onPress={() => capture.exportCSV(recording)} />
    </View>)}
  </Panel>;
}

const styles = StyleSheet.create({
  log: { minHeight: 60, maxHeight: 240, borderWidth: 1, borderColor: palette.line, borderRadius: radius.md, backgroundColor: palette.canvas },
  timestamps: { padding: 14, color: palette.ink, fontSize: 13, lineHeight: 21, fontFamily: Platform.OS === 'ios' || Platform.OS === 'macos' ? 'Menlo' : 'monospace' },
});
