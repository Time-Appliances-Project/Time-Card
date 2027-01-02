import { View } from 'react-native';
import { Text } from '@/components/text';
import { Metric, Panel, labStyles as s } from './components';
import { midiGrandmaster } from './midi-gm-data';
import { midiStamp } from './midi-data';
import type { MIDITimingStatus } from './native';

export function MIDIGMReadout({ status, compact = false }: { status: MIDITimingStatus | null; compact?: boolean }) {
  const { latest, rows } = midiGrandmaster(status);
  const count = (value: number | undefined) => value === undefined ? 'No snapshot' : value.toLocaleString();
  return <View style={{ gap: 14 }}>
    <View style={s.wrap}>
      <Metric label="Sync hardware timestamps · T1" value={count(latest?.syncTimestampCount)} />
      <Metric label="Delay_Req hardware timestamps · T4" value={count(latest?.delayRequestTimestampCount)} />
      {!compact ? <><Metric label="Follow_Up DMA completions" value={count(latest?.followUpDMACompletions)} />
        <Metric label="Delay_Resp DMA completions" value={count(latest?.delayResponseDMACompletions)} />
        <Metric label="Timestamp errors" value={count(latest?.timestampErrors)} />
        <Metric label="Ignored requests" value={count(latest?.ignoredRequests)} /></> : null}
    </View>
    <View style={s.wrap}>
      <Metric label={`Latest T1${latest?.syncSequence !== undefined ? ` · Sync ${latest.syncSequence}` : ''}`} value={midiStamp(latest?.t1) ?? 'Not captured'} detail="Local MAC transmit timestamp" />
      <Metric label={`Latest T4${latest?.delaySequence !== undefined ? ` · Delay_Req ${latest.delaySequence}` : ''}`} value={midiStamp(latest?.t4) ?? 'Not captured'} detail="Local MAC receive timestamp" />
    </View>
    <Text style={s.body}>T1 and T4 are independent hardware observations from this Time Stick. They may describe different messages. The follower provides T2/T3 and calculates offset and delay; those values are not available on this grandmaster.</Text>
    {!compact ? <>
      <Text selectable style={s.body}>Domain {latest?.domain ?? status?.control?.domain ?? 'unknown'} · IPv4 · Device {latest?.mac ?? 'not yet reported'} · Generation {latest?.generation ?? 'not yet reported'}</Text>
      <Text style={s.body}>DMA completion counters describe packet submission, not additional hardware timestamps. Snapshot delivery over USB is separate from Ethernet timestamp capture. These measurements do not establish UTC traceability or absolute timing accuracy.</Text>
      {rows.slice(-6).reverse().map((row, index) => <View key={`${row.sequence}-${index}`} style={s.divider}>
        <Text style={s.strong}>Snapshot {row.sequence} · generation {row.generation}</Text>
        <Text selectable style={s.body}>T1{row.syncSequence !== undefined ? ` · Sync ${row.syncSequence}` : ''}: {midiStamp(row.t1) ?? 'not captured'}{ '\n' }
          T4{row.delaySequence !== undefined ? ` · Delay_Req ${row.delaySequence}` : ''}: {midiStamp(row.t4) ?? 'not captured'}</Text>
      </View>)}
    </> : null}
  </View>;
}
export function MIDIGMDashboard({ status }: { status: MIDITimingStatus | null }) {
  return <Panel title="Hardware grandmaster timestamps" detail="Clock and timestamp capture run on Time Stick. Time Card Studio sends controls and displays device reports."><MIDIGMReadout status={status} /></Panel>;
}
