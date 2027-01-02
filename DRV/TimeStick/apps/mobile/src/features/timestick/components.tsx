import { ReactNode, useState } from 'react';
import { Pressable, StyleSheet, View, type StyleProp, type ViewStyle } from 'react-native';
import Svg, { Line, Polyline } from 'react-native-svg';
import { Text } from '@/components/text';
import { FormField } from '@/components/forms';
import { Card } from '@/components/ui';
import { palette, radius } from '@/theme/tokens';
import { TimingSample } from './simulation';

export function Panel({ title, detail, children, style }: { title: string; detail?: string; children: ReactNode; style?: StyleProp<ViewStyle> }) {
  return <Card style={[styles.panel, style]}>
    <Text accessibilityRole="header" style={styles.title}>{title}</Text>
    {detail ? <Text style={styles.detail}>{detail}</Text> : null}
    {children}
  </Card>;
}

export function Disclosure({ title, subtitle, defaultOpen = false, children }: { title: string; subtitle?: string; defaultOpen?: boolean; children: ReactNode }) {
  const [open, setOpen] = useState(defaultOpen);
  return <View style={{ gap: 10 }}>
    <Pressable accessibilityRole="button" accessibilityState={{ expanded: open }} accessibilityLabel={title}
      onPress={() => setOpen(!open)} style={{ padding: 16, borderRadius: radius.md, backgroundColor: palette.surface, borderWidth: 1, borderColor: palette.line }}>
      <View style={labStyles.row}><View style={{ flex: 1, gap: 4 }}><Text style={labStyles.strong}>{title}</Text>
        {subtitle ? <Text style={styles.detail}>{subtitle}</Text> : null}</View><Text style={labStyles.strong}>{open ? '−' : '+'}</Text></View>
    </Pressable>
    <View style={!open ? { display: 'none' } : undefined}>{children}</View>
  </View>;
}

export function Choices<T extends string>({ label, values, value, onChange, disabled = false }: {
  label: string; values: readonly { value: T; label: string }[]; value: T; onChange: (v: T) => void; disabled?: boolean;
}) {
  return <View style={styles.panel}>
    <Text style={styles.label}>{label}</Text>
    <View style={styles.wrap}>{values.map((item) => <Pressable key={item.value} accessibilityRole="button"
      accessibilityLabel={`${label}: ${item.label}`} accessibilityState={{ selected: value === item.value, disabled }} disabled={disabled}
      onPress={() => onChange(item.value)} style={[styles.choice, value === item.value && styles.selected, disabled && { opacity: 0.5 }]}>
      <Text style={[styles.choiceText, value === item.value && styles.selectedText]}>{item.label}</Text>
    </Pressable>)}</View>
  </View>;
}

export function Numeric({ label, value, onChange, hint, disabled = false }: { label: string; value: number; onChange: (v: number) => void; hint?: string; disabled?: boolean }) {
  const [draft, setDraft] = useState({ value, text: String(value) });
  const text = Object.is(draft.value, value) ? draft.text : Number.isFinite(value) ? String(value) : '';
  return <FormField label={label} hint={hint} value={text} editable={!disabled} autoCapitalize="none" autoCorrect={false}
    keyboardType="numbers-and-punctuation" onChangeText={(v) => {
      const parsed = v.trim() && /^[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?$/.test(v) ? Number(v) : NaN;
      setDraft({ value: parsed, text: v }); onChange(parsed);
    }} />;
}

export function Metric({ label, value, detail }: { label: string; value: string; detail?: string }) {
  return <View style={styles.metric}><Text style={styles.detail}>{label}</Text><Text selectable style={styles.metricValue}>{value}</Text>
    {detail ? <Text style={styles.detail}>{detail}</Text> : null}</View>;
}

export function ns(value: number | null | undefined) {
  return value === null || value === undefined ? 'No sample' : `${value.toLocaleString(undefined, { maximumFractionDigits: 1 })} ns`;
}

export function OffsetChart({ samples }: { samples: TimingSample[] }) {
  const recent = samples.slice(-120);
  const values = recent.flatMap((s) => s.accepted && s.offsetNs !== null ? [s.offsetNs] : []);
  const limit = Math.max(1, ...values.map(Math.abs));
  const segments: string[][] = [[]];
  recent.forEach((s, i) => {
    if (!s.accepted || s.offsetNs === null) { if (segments[segments.length - 1].length) segments.push([]); return; }
    segments[segments.length - 1].push(`${8 + i / Math.max(1, recent.length - 1) * 304},${70 - s.offsetNs / limit * 54}`);
  });
  return <View accessibilityLabel={`Simulated offset plot, ${values.length} accepted samples. Vertical range plus or minus ${ns(limit)}.`}>
    <View style={styles.chartLabels}><Text style={styles.detail}>+{ns(limit)}</Text><Text style={styles.detail}>Latest 120 samples</Text></View>
    <Svg width="100%" height={140} viewBox="0 0 320 140">
      <Line x1={8} y1={70} x2={312} y2={70} stroke={palette.line} strokeDasharray="4 4" />
      {segments.filter((p) => p.length > 1).map((points, i) => <Polyline key={i} points={points.join(' ')} stroke={palette.teal} strokeWidth={2.5} fill="none" />)}
    </Svg>
    <View style={styles.chartLabels}><Text style={styles.detail}>-{ns(limit)}</Text><Text style={styles.detail}>Elapsed simulation time</Text></View>
    {!values.length ? <Text style={styles.detail}>Start a simulation to plot offset. Missing and rejected samples appear as gaps.</Text> : null}
  </View>;
}

export const labStyles = StyleSheet.create({
  body: { color: palette.muted, fontSize: 14, lineHeight: 21 },
  strong: { color: palette.ink, fontSize: 16, fontWeight: '800' },
  wrap: { flexDirection: 'row', flexWrap: 'wrap', gap: 10 },
  row: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: 12 },
  divider: { borderTopWidth: 1, borderTopColor: palette.line, paddingTop: 12, gap: 6 },
  message: { backgroundColor: palette.paleGold, borderRadius: radius.md, padding: 16 },
  hero: { backgroundColor: palette.navy, padding: 22, borderRadius: radius.lg, gap: 12 },
  heroTitle: { color: palette.white, fontSize: 28, fontWeight: '800' },
  heroBody: { color: '#DCEAE5', fontSize: 14, lineHeight: 21 },
  badge: { color: '#B5F0D5', fontSize: 12, fontWeight: '900', letterSpacing: 1.2 },
});

const styles = StyleSheet.create({
  panel: { gap: 14 }, title: { fontSize: 19, fontWeight: '800', color: palette.ink },
  label: { color: palette.ink, fontSize: 13, fontWeight: '800' },
  detail: { color: palette.muted, fontSize: 12, lineHeight: 18 },
  wrap: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  choice: { minHeight: 44, justifyContent: 'center', paddingHorizontal: 14, paddingVertical: 10, borderRadius: radius.md,
    borderWidth: 1, borderColor: palette.line, backgroundColor: palette.surface },
  selected: { backgroundColor: palette.teal, borderColor: palette.teal },
  choiceText: { color: palette.ink, fontSize: 13, fontWeight: '700' }, selectedText: { color: palette.white },
  metric: { flex: 1, minWidth: 135, paddingVertical: 8, gap: 4 }, metricValue: { color: palette.ink, fontSize: 21, fontWeight: '800' },
  chartLabels: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', gap: 8 },
});
