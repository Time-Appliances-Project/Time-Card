import { useEffect, useState } from 'react';
import { ScrollView, StyleSheet, View, useWindowDimensions } from 'react-native';
import { router, Stack, useLocalSearchParams } from 'expo-router';
import { SafeAreaView } from 'react-native-safe-area-context';
import { StatusBar } from 'expo-status-bar';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { Screen } from '@/components/ui';
import { palette } from '@/theme/tokens';
import { TimeStickHeader } from '@/features/timestick/brand';
import { Choices, Panel, Disclosure, labStyles as s } from '@/features/timestick/components';
import { MIDITimingDashboard } from '@/features/timestick/midi-dashboard';
import { MIDITimingPanel, MIDITimingControls, MIDITimingDiagnostics } from '@/features/timestick/midi-timing-panel';
import { useTimeStick } from '@/features/timestick/use-timestick';
import { useMIDITiming } from '@/features/timestick/use-midi-timing';
import { midiSession } from '@/features/timestick/midi-session';
import { savedMIDIDashboard } from '@/features/timestick/midi-data';
import { nativeTimeStick, type MIDISavedRun, type MIDITimingStatus } from '@/features/timestick/native';
import { exportTimeStickFile } from '@/features/timestick/export';
import { SimulationWorkspace } from '@/features/timestick/simulation-workspace';
import { TimeStickFirmwarePanel } from '@/features/timestick/firmware-panel';
import { GNSSPanel } from '@/features/timestick/gnss-panel';
import { ClockBridgePanel } from '@/features/timestick/clock-bridge-panel';
import { PPSPanel } from '@/features/timestick/pps-panel';
import { SavedPPSCaptures } from '@/features/timestick/pps-capture-panel';
import { usePPSCapture } from '@/features/timestick/use-pps-capture';
import { isDesktop } from '@/utils/desktop';
import { PTPProgressPanel } from '@/features/timestick/ptp-progress-panel';

type Tab = 'Device' | 'Dashboard' | 'Runs';
const tabs: Tab[] = ['Device', 'Dashboard', 'Runs'];
export default function TimeStickScreen() {
  const wide = useWindowDimensions().width >= 1000;
  const lab = useTimeStick('simulation');
  const midi = useMIDITiming(), session = midiSession(midi.status);
  const ppsCapture = usePPSCapture(midi.status);
  const query = useLocalSearchParams();
  const [mode, setMode] = useState<'hardware' | 'simulation'>('hardware');
  const [tab, setTab] = useState<Tab>(query.dashboard === '1' || query.cockpit === '1' ? 'Dashboard' : 'Device');
  const [fullScreen, setFullScreen] = useState(false);
  const [runs, setRuns] = useState<MIDISavedRun[]>([]);
  const [saved, setSaved] = useState<MIDITimingStatus | null>(null);
  const [runMessage, setRunMessage] = useState('');
  useEffect(() => {
    if (tab !== 'Runs') return;
    let cancelled = false;
    void nativeTimeStick?.midiSavedRuns?.().then(value => { if (!cancelled) setRuns(value); })
      .catch(() => { if (!cancelled) setRunMessage('Saved sessions could not be read.'); });
    return () => { cancelled = true; };
  }, [tab, midi.status?.uniqueExchanges, midi.status?.grandmaster?.uniqueSnapshots]);
  const dashboard = <MIDITimingDashboard controller={midi} saved={saved} fullScreen={fullScreen} onToggleFullScreen={() => setFullScreen(!fullScreen)} />;
  const simulation = <SimulationWorkspace lab={lab} fullScreen={fullScreen} onToggleFullScreen={() => setFullScreen(!fullScreen)} />;
  if (fullScreen) return <SafeAreaView edges={['top', 'left', 'right', 'bottom']} style={styles.fullScreen}>
    <Stack.Screen options={{ headerShown: false }} /><StatusBar style="dark" />
    <ScrollView contentContainerStyle={styles.fullContent} keyboardShouldPersistTaps="handled">{mode === 'simulation' ? simulation : dashboard}</ScrollView>
  </SafeAreaView>;
  return <Screen style={styles.screen}>
    <Stack.Screen options={{ headerShown: true }} />
    <TimeStickHeader eyebrow="Time. Measure. Compare. Have Fun." title="Time Stick" />
    {isDesktop() ? <ActionButton label="TimeNIC" kind="secondary" disabled={session.unsettled} onPress={() => router.push('/time-nic')} /> : null}
    {mode === 'simulation' ? <><ActionButton label="Return to Time Stick" kind="secondary" onPress={() => { lab.stop(); setMode('hardware'); }} />{simulation}</> : <>
      <Choices label="Time Stick section" value={tab} values={tabs.map(value => ({ value, label: value }))} onChange={setTab} />
      {session.unsettled && (tab === 'Runs' || saved) ? <Panel title={session.label}>
        <MIDITimingControls controller={midi} /><Text style={s.body}>The connected device and saved recordings are separate. Stop controls always apply to the connected Time Stick.</Text>
      </Panel> : null}
      {tab === 'Device' ? <>
        <View style={{ flexDirection: wide ? 'row' : 'column', gap: 16, alignItems: 'stretch' }}>
        <View style={wide && { flex: 1 }}><MIDITimingPanel controller={midi} onOpenDashboard={() => { setSaved(null); setTab('Dashboard'); }} /></View>
        <View style={wide && { flex: 1 }}><PTPProgressPanel status={midi.status} fillHeight={wide} /></View>
        </View>
        {midi.available || nativeTimeStick?.clockPulsePreview ? <Disclosure title="Precision clock and pulses"
          subtitle={nativeTimeStick?.clockRequestFlashPermission ? 'Audio, vibration and flashlight pulses · Test without a Time Stick' : 'Bidirectional clock bridge · Audio, vibration and light'}>
          <ClockBridgePanel controller={midi} />
        </Disclosure> : null}
        {midi.available ? <>
          <Disclosure title="PPS settings" subtitle="Capture or generate one pulse per second"><PPSPanel controller={midi} capture={ppsCapture} /></Disclosure>
          <Disclosure title="Firmware" subtitle="Load timing mode and manage updates">
            <TimeStickFirmwarePanel controller={midi} />
          </Disclosure>
          <Disclosure title="GNSS serial" subtitle="Receiver data, baud rate and serial stream"><GNSSPanel controller={midi} /></Disclosure>
          <Disclosure title="Diagnostics" subtitle="Connection health and device details"><MIDITimingDiagnostics controller={midi} /></Disclosure>
        </> : null}
      </> : null}
      {tab === 'Dashboard' ? <>
        {saved ? <ActionButton label="Return to connected device" kind="secondary" onPress={() => setSaved(null)} /> : null}
        {dashboard}
      </> : null}
      {tab === 'Runs' ? <><Panel title="Saved hardware sessions" detail="Stored on this device. Up to 20 sessions and 32 MB are retained; older sessions are removed as storage fills. Export recordings you want to keep.">
        {midi.error ? <Text accessibilityLiveRegion="polite" style={s.body}>{midi.error}</Text> : null}
        <Text style={s.body}>{runMessage || (!runs.length ? 'Completed measurements will appear here after a PTP run.' : 'Open a recording to inspect its graphs and timestamps.')}</Text>
        {runs.map(run => <View key={run.id} style={s.divider}>
          <Text style={s.strong}>{new Date(run.startedAt).toLocaleString()}</Text>
          <Text selectable style={s.body}>{run.sampleCount} {run.firmwareRole === 'DualRole' ? 'role-specific observations' : run.firmwareRole === 'HardwareGM' ? 'GM timestamp snapshots' : 'exchanges'} · {run.deviceMAC || 'Time Stick'}</Text>
          <View style={s.wrap}>
            <ActionButton label="View recording" kind="secondary" disabled={midi.busy || session.unsettled} onPress={() => void midi.action(async () => {
              const file = await nativeTimeStick!.midiReadRun!(run.id); setSaved(savedMIDIDashboard(file.json)); setTab('Dashboard');
            })} />
            <ActionButton label="Export JSON" kind="secondary" disabled={midi.busy} icon="share-outline" onPress={() => void midi.action(async () => {
              const file = await nativeTimeStick!.midiReadRun!(run.id); await exportTimeStickFile(file.fileName, file.json);
            })} />
          </View>
        </View>)}
        {midi.status?.reportAvailable ? <ActionButton label="Export current diagnostic report" kind="secondary" disabled={midi.busy} onPress={() => void midi.action(async () => {
          const file = await midi.exportRun(); await exportTimeStickFile(file.fileName, file.json);
        })} /> : null}
      </Panel><SavedPPSCaptures capture={ppsCapture} /></> : null}
    </>}
    <Disclosure title="Contest and more" subtitle="Scoreboard, practice and Time Stick requests">
      <View style={s.wrap}>
        <ActionButton label="Servo contest" kind="secondary" icon="trophy-outline" disabled={session.unsettled || midi.busy} onPress={() => router.push('/timestick-contest')} />
        <ActionButton label="Scoreboard" kind="secondary" icon="podium-outline" disabled={session.unsettled || midi.busy} onPress={() => router.push({ pathname: '/timestick-contest', params: { view: 'scoreboard' } })} />
        <ActionButton label="Request a Time Stick" kind="secondary" icon="cube-outline" disabled={session.unsettled || midi.busy} onPress={() => router.push('/timestick-request')} />
      </View>
      <ActionButton label="Practice in simulation" kind="secondary" disabled={midi.busy || session.unsettled || midi.status?.gnss?.mayOwnIO || midi.status?.gnss?.mayOwnRX}
        onPress={() => { void midi.disconnect(); setMode('simulation'); }} />
    </Disclosure>
  </Screen>;
}
const styles = StyleSheet.create({
  screen: { width: '100%', maxWidth: 1800, alignSelf: 'center' },
  fullScreen: { flex: 1, backgroundColor: palette.canvas },
  fullContent: { padding: 16, gap: 16, flexGrow: 1 },
});
