import { useMemo, useRef, useState } from 'react';
import { Platform, ScrollView, StyleSheet, View, type NativeScrollEvent, type NativeSyntheticEvent } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { palette, radius } from '@/theme/tokens';
import { Panel, labStyles as s } from './components';
import { ptpProgress } from './ptp-progress';
import type { MIDITimingStatus } from './native';

export function PTPProgressPanel({ status, fillHeight = false }: { status: MIDITimingStatus | null; fillHeight?: boolean }) {
  const [following, setFollowing] = useState(true), scroll = useRef<ScrollView>(null);
  const followingRef = useRef(true), manuallyPaused = useRef(false);
  const previousScroll = useRef<{ height: number; offset: number } | null>(null);
  const rows = useMemo(() => ptpProgress(status), [status]);
  function updateFollowing(next: boolean) {
    if (followingRef.current === next) return;
    followingRef.current = next;
    setFollowing(next);
  }
  function handleScroll({ nativeEvent }: NativeSyntheticEvent<NativeScrollEvent>) {
    const height = nativeEvent.contentSize.height, offset = nativeEvent.contentOffset.y;
    const previous = previousScroll.current;
    previousScroll.current = { height, offset };
    // A new line can move the bottom before scrollToEnd completes. Keep following
    // through that layout event, but treat a changed offset as a user scroll.
    if (followingRef.current && previous && height > previous.height && Math.abs(offset - previous.offset) < 1) return;
    if (!manuallyPaused.current) updateFollowing(height - nativeEvent.layoutMeasurement.height - offset <= 24);
  }
  function toggleFollowing() {
    if (followingRef.current) {
      manuallyPaused.current = true;
      updateFollowing(false);
    } else {
      manuallyPaused.current = false;
      updateFollowing(true);
      scroll.current?.scrollToEnd({ animated: true });
    }
  }
  return <Panel title="PTP progress" detail="Device acknowledgments, offset, delay and applied frequency correction." style={fillHeight ? styles.fillPanel : undefined}>
    <View style={s.row}><Text style={s.body}>{status?.connected && status.receiving ? 'Connected' : 'Offline'} · Latest {rows.length} lines</Text>
      <ActionButton label={following ? 'Pause scrolling' : 'Follow latest'} kind="secondary" onPress={toggleFollowing} />
    </View>
    <ScrollView ref={scroll} style={[styles.console, fillHeight ? styles.fillConsole : styles.compactConsole]} nestedScrollEnabled
      onContentSizeChange={() => { if (followingRef.current) scroll.current?.scrollToEnd({ animated: false }); }}
      onLayout={() => { if (followingRef.current) scroll.current?.scrollToEnd({ animated: false }); }}
      onScroll={handleScroll} scrollEventThrottle={16}>
      <ScrollView horizontal nestedScrollEnabled contentContainerStyle={{ padding: 14 }}>
        <Text selectable style={styles.text}>{rows.join('\n') || 'Waiting for PTP. Connect Time Stick and start a run.'}</Text>
      </ScrollView>
    </ScrollView>
  </Panel>;
}
const styles = StyleSheet.create({
  fillPanel: { flex: 1 },
  console: { minHeight: 100, backgroundColor: palette.canvas, borderWidth: 1, borderColor: palette.line, borderRadius: radius.md },
  compactConsole: { maxHeight: 240 },
  fillConsole: { flex: 1 },
  text: { color: palette.ink, fontSize: 12, lineHeight: 21, fontFamily: Platform.OS === 'ios' || Platform.OS === 'macos' ? 'Menlo' : 'monospace' },
});
