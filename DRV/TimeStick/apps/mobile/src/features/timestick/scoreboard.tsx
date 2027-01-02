import { useState } from 'react';
import { StyleSheet, View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { palette, radius } from '@/theme/tokens';
import { ContestBoard, LeaderboardEntry } from '../../../../../packages/timing-lab/contest';
import { TimeStickConfig } from './model';
import { labStyles as s, Metric, ns, Panel } from './components';

const servoNames = { pi: 'PI', linreg: 'LinReg', kalman: 'Kalman', adaptive: 'Adaptive PI' };
const seconds = (value: number | null) => value === null ? 'Not acquired' : `${value} s`;
const standing = (entry: LeaderboardEntry) => entry.rank === null ? 'Practice' : `#${entry.rank}`;

export function ContestScoreboard({ board, signedIn, busy, onRefresh, onMore, onWithdraw, onSignIn, onTry }: {
  board: ContestBoard | null; signedIn: boolean; busy: boolean;
  onRefresh: () => void; onMore: () => void; onWithdraw: () => void; onSignIn: () => void;
  onTry: (servo: TimeStickConfig['servo']) => void;
}) {
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const mine = board?.myEntry;
  const other = board?.entries.find(entry => entry.id === selectedId)
    ?? (board?.leader?.id !== mine?.id ? board?.leader : board?.entries.find(entry => !entry.isMine));
  return <Panel title="Contest scoreboard" detail="Same challenge. Shared measurements. Find your next personal best.">
    {!signedIn ? <>
      <Text style={s.body}>Sign in to see this edition’s contestants, your rank and side-by-side comparisons. You can practice in Challenge without an account or a Time Stick.</Text>
      <ActionButton label="Sign in to see the scoreboard" onPress={onSignIn} />
    </> : <>
      <ActionButton label="Refresh scoreboard" kind="secondary" disabled={busy} onPress={onRefresh} />
      {!board ? <Text style={s.body}>Standings have not loaded. Refresh to try again.</Text> : <>
        <View style={s.wrap}><Metric label="Contestants" value={String(board.totalEntries)} /><Metric label="Qualified" value={String(board.qualifiedEntries)} /></View>
        <Text style={s.body}>{board.isOpen ? 'Submissions open' : 'Submissions closed'} · Updated {new Date(board.fetchedAt).toLocaleTimeString()}. Refresh for the latest standings.</Text>
        {mine ? <View style={styles.personal}>
          <Text style={styles.overline}>YOUR STANDING</Text>
          <Text style={s.strong}>{standing(mine)} · {mine.alias}</Text>
          <Text style={s.body}>{servoNames[mine.servo.kind]} · RMS {ns(mine.metrics.rmsNs)}</Text>
          <Text style={s.body}>{mine.rank === null ? 'Keep tuning to qualify for a rank.' : board.leader
            ? `${ns(Math.max(0, mine.metrics.rmsNs - board.leader.metrics.rmsNs))} RMS gap to the leader. Lower is better.` : ''}</Text>
        </View> : <Text style={s.body}>Run a challenge and submit your tuning to see your personal standing here.</Text>}
        {mine && other && !selectedId ? <Comparison mine={mine} other={other} /> : null}
        <Text style={s.body}>{board.rules.ranking}</Text>
        {!board.entries.length ? <Text style={s.strong}>The starting line is yours. Submit the first result!</Text> : null}
        {board.entries.map(entry => <View key={entry.id} style={[styles.entry, entry.isMine && styles.personal]}>
          <View style={s.row}><Text style={styles.rank}>{standing(entry)}</Text><View style={styles.identity}>
            <Text style={s.strong}>{entry.alias}{entry.isMine ? ' · You' : ''}</Text><Text style={s.body}>{servoNames[entry.servo.kind]}</Text>
          </View></View>
          <View style={s.wrap}><Metric label="RMS offset" value={ns(entry.metrics.rmsNs)} /><Metric label="p95 |offset|" value={ns(entry.metrics.p95Ns)} /></View>
          <Text style={s.body}>Acquisition {seconds(entry.metrics.acquisitionSeconds)} · Recovery {seconds(entry.metrics.recoverySeconds)} · Lock {entry.metrics.lockedPercent.toFixed(1)}%</Text>
          {mine && !entry.isMine ? <ActionButton label={other?.id === entry.id ? `Comparing with ${entry.alias}` : `Compare with ${entry.alias}`} kind="secondary"
            disabled={busy || other?.id === entry.id} onPress={() => setSelectedId(entry.id)} /> : null}
          {mine && !entry.isMine && selectedId === entry.id ? <Comparison mine={mine} other={entry} /> : null}
          <ActionButton label={`Try tuning from ${entry.alias}`} kind="secondary" disabled={busy} onPress={() => onTry(entry.servo)} />
        </View>)}
        {board.nextPage !== null ? <ActionButton label="Load more contestants" kind="secondary" disabled={busy} onPress={onMore} /> : null}
        {mine ? <ActionButton label="Withdraw my shared entry" kind="secondary" disabled={busy} onPress={onWithdraw} /> : null}
      </>}
    </>}
  </Panel>;
}

function Comparison({ mine, other }: { mine: LeaderboardEntry; other: LeaderboardEntry }) {
  return <View style={styles.comparison}>
          <Text accessibilityRole="header" style={s.strong}>Compare results</Text>
          <View style={styles.comparisonRow}><Text style={styles.label}>Measurement</Text><Text style={styles.cell}>You</Text><Text style={styles.cell}>{other.alias}</Text></View>
          {[
            ['Rank', standing(mine), standing(other)],
            ['Servo', servoNames[mine.servo.kind], servoNames[other.servo.kind]],
            ['RMS offset ↓', ns(mine.metrics.rmsNs), ns(other.metrics.rmsNs)],
            ['p95 |offset| ↓', ns(mine.metrics.p95Ns), ns(other.metrics.p95Ns)],
            ['Peak |offset| ↓', ns(mine.metrics.peakNs), ns(other.metrics.peakNs)],
            ['Acquisition ↓', seconds(mine.metrics.acquisitionSeconds), seconds(other.metrics.acquisitionSeconds)],
            ['Recovery ↓', seconds(mine.metrics.recoverySeconds), seconds(other.metrics.recoverySeconds)],
            ['Lock coverage ↑', `${mine.metrics.lockedPercent.toFixed(1)}%`, `${other.metrics.lockedPercent.toFixed(1)}%`],
            ['Holdover error ↓', ns(mine.metrics.holdoverEndErrorNs), ns(other.metrics.holdoverEndErrorNs)],
          ].map(([label, you, them]) => <View key={label} style={styles.comparisonRow}>
            <Text style={styles.label}>{label}</Text><Text selectable style={styles.cell}>{you}</Text><Text selectable style={styles.cell}>{them}</Text>
          </View>)}
          <Text style={s.body}>↓ Lower is better. ↑ Higher is better. Rank uses RMS, then acquisition time; the other measurements show tradeoffs.</Text>
        </View>;
}

const styles = StyleSheet.create({
  personal: { backgroundColor: palette.paleGold, borderRadius: radius.md, padding: 16, gap: 8 },
  overline: { color: palette.ink, fontSize: 12, letterSpacing: 1, fontWeight: '800' },
  entry: { borderTopWidth: 1, borderTopColor: palette.line, paddingVertical: 16, gap: 10 },
  rank: { color: palette.teal, fontSize: 23, fontWeight: '900', minWidth: 46 },
  identity: { flex: 1 }, comparison: { gap: 12 },
  comparisonRow: { flexDirection: 'row', gap: 8, paddingBottom: 8, borderBottomWidth: 1, borderBottomColor: palette.line },
  label: { flex: 1.2, color: palette.muted, fontSize: 12, lineHeight: 18 },
  cell: { flex: 1, color: palette.ink, fontSize: 13, lineHeight: 18, textAlign: 'right', fontWeight: '600' },
});
