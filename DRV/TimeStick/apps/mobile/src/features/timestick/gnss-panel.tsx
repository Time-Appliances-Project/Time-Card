import { useMemo, useState } from 'react';
import { Platform, ScrollView, StyleSheet, Switch, TextInput, View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { palette, radius } from '@/theme/tokens';
import { Choices, Metric, Panel, labStyles as s } from './components';
import { GNSSMonitor } from './gnss';
import type { MIDITimingController } from './use-midi-timing';

export function GNSSPanel({ controller: c }: { controller: MIDITimingController }) {
  const snapshot = c.status?.connected ? c.status.gnss : undefined;
  // Native retains a bounded chunk window, so this view can stay pure across React render retries.
  const data = useMemo(() => new GNSSMonitor().update(snapshot), [snapshot]);
  const [baud, setBaud] = useState('9600');
  const [direction, setDirection] = useState<'receive' | 'transmit'>('receive');
  const [outputAcknowledged, setOutputAcknowledged] = useState(false);
  const [txHex, setTXHex] = useState('');
  const [raw, setRaw] = useState<'hidden' | 'text' | 'hex'>('hidden');
  const supported = snapshot?.availability === 'available';
  const canTransmit = Platform.OS !== 'android' && !!snapshot?.sharedControls;
  const fresh = Number.isFinite(snapshot?.statusAgeSeconds) && snapshot!.statusAgeSeconds! >= 0 && snapshot!.statusAgeSeconds! < 3;
  const busy = c.busy || c.status?.commandBusy;
  const ioOwned = snapshot?.mayOwnIO || snapshot?.mayOwnRX || snapshot?.active || snapshot?.serialMode === 'tx';
  const txMode = snapshot?.serialMode === 'tx';
  const txValid = /^(?:[0-9a-fA-F]{2}\s*){1,4}$/.test(txHex.trim());
  const selectedBaud = snapshot?.supportedBaudRates.includes(Number(baud)) ? baud : String(snapshot?.supportedBaudRates[0] ?? '');
  const position = data.live ? data.position : null;
  return <Panel title="GNSS" detail="Serial data from the GNSS header. Receiver monitoring does not change the PTP clock.">
    {c.transport === 'ncm' ? <Text style={s.body}>GNSS monitoring is not exposed by the Ethernet timing protocol. USB MIDI firmware support is separate.</Text> : !c.status?.connected ? <Text style={s.body}>Connect Time Stick to check GNSS serial support.</Text> : <>
      {snapshot?.availability !== 'available' ? <>
        <Text style={s.body}>{snapshot?.availability === 'unsupported'
          ? 'The connected firmware does not provide GNSS serial monitoring. A firmware update is required.'
          : 'Check whether this firmware can read the GNSS header.'}</Text>
        <ActionButton label="Check GNSS support" kind="secondary" disabled={busy || !c.status.receiving || !c.status.commandPortAvailable}
          onPress={() => void c.gnssCommand({ operation: 'identify' })} />
      </> : <>
        <View style={s.wrap}>
          <Metric label="Serial port" value="GNSS header" />
          <Metric label="Applied format" value={snapshot.baudRate && snapshot.framing ? `${snapshot.baudRate} · ${snapshot.framing}` : 'Not configured'} />
        </View>
        {!ioOwned && canTransmit ? <Choices label="Serial direction" value={direction} disabled={busy}
          values={[{ value: 'receive', label: 'Receive' }, { value: 'transmit', label: 'Transmit' }]}
          onChange={value => { setDirection(value); setOutputAcknowledged(false); }} /> : null}
        {!ioOwned ? <Choices label="Baud rate" value={selectedBaud} disabled={busy}
          values={snapshot.supportedBaudRates.map(value => ({ value: String(value), label: String(value) }))} onChange={setBaud} /> : null}
        {!ioOwned && direction === 'transmit' && canTransmit ? <View style={s.wrap}>
          <Switch accessibilityLabel="GNSS header output direction acknowledged" value={outputAcknowledged} disabled={busy} onValueChange={setOutputAcknowledged} />
          <Text style={s.body}>I have checked the wiring. Transmit switches the GNSS header’s shared PPS/serial direction to output.</Text>
        </View> : null}
        <View style={s.wrap}>
          {!ioOwned ? <ActionButton label={direction === 'transmit' && canTransmit ? 'Enable GNSS transmit' : 'Start GNSS receive'} icon="radio-outline"
            disabled={busy || !c.status.receiving || !selectedBaud || (direction === 'transmit' && canTransmit && !outputAcknowledged)}
            onPress={() => void c.gnssCommand(direction === 'transmit' && canTransmit
              ? { operation: 'startTX', baudRate: Number(selectedBaud), headerOutputAcknowledged: outputAcknowledged }
              : { operation: 'start', baudRate: Number(selectedBaud) })} /> :
            <ActionButton label="Stop GNSS / PPS" kind="secondary" disabled={busy || !c.status.commandPortAvailable}
              onPress={() => void c.gnssCommand({ operation: 'stop' })} />}
          <ActionButton label="Refresh status" kind="secondary" disabled={busy || !c.status.receiving || !c.status.commandPortAvailable}
            onPress={() => void c.gnssCommand({ operation: 'identify' })} />
        </View>
        {txMode ? <View style={styles.transmit}>
          <TextInput accessibilityLabel="Serial bytes in hexadecimal" placeholder="Hex bytes, for example 0D 0A" value={txHex}
            onChangeText={setTXHex} editable={!busy} maxLength={16} autoCapitalize="characters" autoCorrect={false} style={styles.input} />
          <ActionButton label="Send serial bytes" kind="secondary" disabled={busy || !txValid || !fresh}
            onPress={() => void c.gnssCommand({ operation: 'write', hex: txHex })} />
          <Text style={s.body}>Up to four bytes per send. Accepted by FIFO: {snapshot.lastTXAccepted ?? 0} last, {snapshot.txAcceptedTotal ?? 0} total. Receiver delivery is not confirmed.</Text>
        </View> : null}
        <View style={s.wrap}>
          <Metric label="Serial status" value={!fresh ? 'Refresh status' : snapshot.serialMode === 'fault' ? 'Fault, Stop required' : txMode ? 'Transmit enabled' : !snapshot.active ? 'Stopped' : snapshot.lastRXAgeSeconds === undefined
            ? 'Waiting for data' : snapshot.lastRXAgeSeconds < 3 ? 'Receiving' : 'No recent bytes'} />
          <Metric label="RX bytes" value={`${snapshot.rxBytes}${snapshot.counterSaturated ? '+' : ''}`} />
          <Metric label="Dropped RX bytes" value={String(snapshot.droppedBytes)} />
        </View>
        <View style={s.wrap}>
          <Metric label="Receiver fix" value={position?.fix || (data.position ? 'Stale / stopped' : 'Not received')} />
          <Metric label="Receiver UTC" value={position?.utc || 'Not received'} />
          <Metric label="Satellites used" value={position?.satellites === undefined ? 'Not received' : String(position.satellites)} />
        </View>
        {position?.valid ? <Text selectable style={s.body}>
          {position.latitude?.toFixed(6)}°, {position.longitude?.toFixed(6)}°
          {position.altitudeMeters === undefined ? '' : ` · ${position.altitudeMeters.toFixed(1)} m MSL`}
        </Text> : null}
        <Choices label="Serial stream" value={raw} values={[{ value: 'hidden', label: 'Summary' }, { value: 'text', label: 'Text' }, { value: 'hex', label: 'Hex' }]} onChange={setRaw} />
        {raw !== 'hidden' ? <ScrollView style={styles.console} nestedScrollEnabled>
          <Text selectable style={styles.bytes}>{(raw === 'hex' ? data.hex : data.text) || 'No serial bytes received.'}</Text>
        </ScrollView> : null}
        <Text style={s.body}>Retained stream: {data.validSentences} valid NMEA sentences · {data.invalidSentences} rejected · {data.gaps} gaps.
          {' '}GGA and RMC are decoded. Other data remains available as text or hex. The stream stays in memory on this device.</Text>
        {raw !== 'hidden' && snapshot.clientDroppedBytes > 0 ? <Text style={s.body}>{snapshot.clientDroppedBytes} older bytes have left the bounded display buffer.</Text> : null}
      </>}
      {snapshot?.error || c.error ? <Text accessibilityLiveRegion="polite" style={styles.error}>{snapshot?.error || c.error}</Text> : null}
      {supported ? <Text style={s.body}>Keep Time Card Studio open while monitoring. Match the receiver baud rate and signal levels. PPS and serial on the GNSS header share direction controls. Stop GNSS / PPS releases both. Without a receiver, no valid GNSS fix is expected.</Text> : null}
    </>}
  </Panel>;
}

const styles = StyleSheet.create({
  transmit: { gap: 12 },
  input: { borderWidth: 1, borderColor: palette.ink, borderRadius: radius.md, padding: 12, color: palette.ink, backgroundColor: palette.canvas },
  console: { maxHeight: 180, minHeight: 80, borderRadius: radius.md, backgroundColor: palette.canvas, padding: 12 },
  bytes: { color: palette.ink, fontSize: 12, lineHeight: 18, fontFamily: Platform.OS === 'ios' ? 'Menlo' : 'monospace' },
  error: { color: palette.danger, fontSize: 14, lineHeight: 21 },
});
