import { WindowsEthernetPeer } from "./windows-ethernet-peer";
import { AppServoPanel } from "./app-servo-panel";
import { View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { Choices, Metric, Numeric, Panel, labStyles as s } from './components';
import { midiDashboard } from './midi-data';
import { midiSession } from './midi-session';
import type { MIDITimingController } from './use-midi-timing';
import { MIDIGMReadout } from './midi-gm-panel';

export function MIDITimingControls({ controller: c }: { controller: MIDITimingController }) {
  const session = midiSession(c.status), busy = c.busy || c.status?.commandBusy;
  const startGM = session.selectedRole === 'grandmaster';
  if (c.status?.control?.profile === 'HostClock' && session.active) return <View style={{ gap: 12 }}>
    <Text style={s.body}>The clock bridge is controlling the Time Stick clock. Use Precision clock and pulses to view synchronization and output settings.</Text>
    <ActionButton label="Stop clock bridge" kind="danger" disabled={c.busy || !session.canStop} onPress={() => void c.command(3)} />
  </View>;
  return <View style={{ gap: 12 }}>
    {session.dualRole && c.roleSelectionAvailable ? <>
      <Choices label="Role for next run" value={session.selectedRole} disabled={!!busy || !session.canSelectRole}
        values={[{ value: 'follower', label: 'Follower' }, { value: 'grandmaster', label: 'Grandmaster' }, ...(c.status?.automaticRoleSupported ? [{ value: 'automatic' as const, label: 'Automatic' }] : [])]} onChange={role => void c.selectRole(role)} />

    </> : null}
    {c.status?.connected ? c.domainSelectionAvailable && c.status.domainSupported ? <>
      <Numeric label="PTP domain" value={c.selectedDomain} disabled={!!busy || !session.ready}
        hint="0 to 255. Match the grandmaster. Domain 0 is the usual default." onChange={c.selectDomain} />
      <Choices label="Common domains" value={String(c.selectedDomain)} disabled={!!busy || !session.ready}
        values={[{ value: '0', label: '0 · Default PTP' }, { value: '42', label: '42 · Time Stick' }]} onChange={v => c.selectDomain(Number(v))} />
      <Text style={s.body}>Hardware domain: {c.status.control?.domain ?? 'Not confirmed'}. Applied and checked when you press Start. The stick retains it until power is removed.</Text>
      {!c.domainValid ? <Text accessibilityLiveRegion="polite" style={s.body}>Enter a whole number from 0 to 255.</Text> : null}
      <ActionButton label="Apply PTP domain" kind="secondary" disabled={!!busy || !session.ready || !c.domainValid} onPress={() => void c.applyDomain()} />
    </> : <Text style={s.body}>Hardware PTP domain: {c.status.control?.domain ?? 42}. Install firmware 75 to select another domain, including 0.</Text> : null}
    {c.status?.connected && c.rateSelectionAvailable ? c.status.exchangeRateSupported ? <>
      <Choices label="PTP exchange rate" value={c.selectedRateHz} disabled={!!busy || !session.ready}
        values={[{ value: '1', label: '1/s · 1 second' }, { value: '2', label: '2/s · 500 ms' }, { value: '4', label: '4/s · 250 ms' }]} onChange={c.selectRate} />
      <Text style={s.body}>{session.active ? `Applied: ${c.status.exchangeRateHz ?? 'unknown'} exchanges/s.` : 'Applied and checked when you tap Start.'} {startGM ? 'Sets the Sync interval.' : 'Sets the requested maximum rate. The grandmaster may require a longer Delay_Req interval; its Delay_Resp interval must be respected.'}</Text>
    </> : <Text style={s.body}>Exchange rate is controlled by this firmware. Update timing firmware to select 1, 2 or 4 exchanges/s.</Text> : null}
    {session.selectedRole === 'automatic' && c.status?.electedRole && c.status.receiving ?
      <Text accessibilityLiveRegion="polite" style={s.strong}>{session.label}</Text> : null}
    <AppServoPanel controller={c} />
    {c.transport !== 'ncm' && c.status?.connected ? <WindowsEthernetPeer role={session.selectedRole} /> : null}
    <View style={s.wrap}>
    {!c.status?.connected ? <ActionButton label={c.transport === 'ncm' ? 'Identify USB Ethernet' : 'Connect Time Stick'} loading={c.busy} disabled={!c.available} icon="link-outline" onPress={() => void c.scan()} /> : <>
      <ActionButton label={session.runningContinuously ? (session.grandmaster ? 'Grandmaster running' : session.completedFollowerExchange ? 'PTP exchanges active' : 'PTP engine active') : session.active ? `${session.grandmaster ? 'Grandmaster' : 'PTP engine'} active · ${c.status?.control?.remainingSeconds} s` : session.selectedRole === 'automatic' ? 'Start automatic PTP' : startGM ? (session.continuous ? 'Start grandmaster' : 'Start grandmaster · 60 s') : session.dualRole ? (session.continuous ? 'Start follower' : 'Start follower · 60 s') : session.continuous ? 'Start PTP' : 'Start PTP · 60 s'}
        icon="play-circle-outline" disabled={busy || !session.ready || !!c.status?.domainSupported && !c.domainValid} onPress={() => void c.command(2)} />
      {!session.fresh && !session.unsettled && c.status?.receiving ? <ActionButton label="Refresh controls" kind="secondary"
        disabled={busy || !c.status.commandPortAvailable} onPress={() => void c.command(1)} /> : null}
      {session.active || session.unsettled ? <ActionButton label={session.grandmaster ? 'Stop grandmaster' : 'Stop PTP'} kind="danger" icon="stop-circle-outline"
        disabled={c.busy || !session.canStop} onPress={() => void c.command(3)} /> : null}
    </>}
    </View>
    {!c.status?.connected && c.ethernetFirstAvailable ? <View style={s.wrap}>
      {c.ethernetFirstTargets.length > 1 ? c.ethernetFirstTargets.map(target => <ActionButton
        key={`${target.interfaceName}/${target.serial}`} label={`Switch ${target.serial} to Timing`} kind="secondary" disabled={c.busy}
        onPress={() => void c.switchEthernetFirst(target)} />) : <ActionButton
        label="Switch Ethernet to Timing" kind="secondary" disabled={c.busy} onPress={() => void c.switchEthernetFirst()} />}
    </View> : null}
    {c.connectionBusy ? <ActionButton label="Cancel connection" kind="secondary" onPress={c.cancelConnection} /> : null}
    {c.status?.screenAwake ? <Text style={s.body}>Screen stays awake during PTP. Locking the device or switching apps requests Stop.</Text> : null}
  </View>;
}

export function MIDITimingPanel({ controller: c, onOpenDashboard }: { controller: MIDITimingController; onOpenDashboard?: () => void }) {
  const { status } = c, model = midiDashboard(status), session = midiSession(status);
  return <Panel title={status?.control?.profile === 'HostClock' && session.active ? 'Clock bridge' : session.label} detail={status?.control?.profile === 'HostClock' && session.active ? 'Device reference · USB clock control' : `Hardware PTP · IPv4 · Domain ${status?.control?.domain ?? 42}`}>
    {!c.available ? <Text style={s.body}>Use an installed Time Card Studio app with USB timing support to connect hardware. Simulation and the contest are available here.</Text> : null}

    <MIDITimingControls controller={c} />
    <Text accessibilityLiveRegion="polite" style={s.body}>{status?.control?.profile === 'HostClock' && session.active
      ? 'Device-to-Time Stick clock synchronization is active.' : c.message}</Text>
    {c.sources.length > 1 ? c.sources.map(source => <ActionButton key={source.id} label={`Connect ${source.name || source.id}`} kind="secondary" disabled={c.busy}
      onPress={() => void c.connect(source.id)} />) : null}
    {status?.shutdownError ? <Text accessibilityLiveRegion="polite" style={s.body}>{status.shutdownError}</Text> : null}
    {status?.connected ? <>
      <View style={s.wrap}>
        <Metric label="Connection" value={status.receiving ? (c.transport === 'ncm' ? 'USB Ethernet' : 'USB MIDI') : 'Waiting for device'} />
        <Metric label={session.grandmaster ? 'Saved GM snapshots' : 'PTP exchanges'} value={String(session.grandmaster ? status.grandmaster?.uniqueSnapshots ?? 0 : status.uniqueExchanges ?? 0)} />
      </View>
      {session.grandmaster ? <MIDIGMReadout status={status} compact /> : model.latest ? <View style={s.wrap}>
        <Metric label="Offset" value={`${model.latest.offsetNanoseconds!.toFixed(1)} ns`} />
        <Metric label="Mean path delay" value={`${model.latest.meanPathDelayNanoseconds!.toFixed(1)} ns`} />
      </View> : null}
      {onOpenDashboard ? <ActionButton label="Open PTP dashboard" kind="secondary" icon="analytics-outline" onPress={onOpenDashboard} /> : null}
    </> : null}
    <Text style={s.body}>Keep Time Card Studio visible during PTP. With two Time Sticks, tap Start on the grandmaster, then promptly on the follower so both can establish the Ethernet link. Runs are saved automatically.</Text>
    {status?.saveError ? <Text style={s.body}>{status.saveError}</Text> : null}
  </Panel>;
}

export function MIDITimingDiagnostics({ controller: c }: { controller: MIDITimingController }) {
  const status = c.status, latest = status?.records?.at(-1), session = midiSession(status);
  return <Panel title="Device diagnostics" detail="Connection health and device acknowledgments. These checks do not start PTP.">
    <View style={s.wrap}>
      <Metric label="USB device" value={status?.sourceName || 'Not connected'} />
      <Metric label="Device MAC" value={status?.grandmaster?.latest?.mac || latest?.mac || (status?.connected && c.transport === 'ncm' ? c.ncmOptions.deviceMAC : 'Not received')} />
      <Metric label="Firmware role" value={status?.control?.profile === 'HostClock' ? 'Device-controlled clock' : session.grandmaster ? 'Hardware grandmaster' : status?.control?.profile === 'AppServo' ? 'App-controlled follower' : status?.control?.profile === 'PI' ? 'Onboard PI follower' : 'Not identified'} />
      <Metric label="Valid frames" value={String(status?.frames ?? 0)} />
      <Metric label="Conflicting measurements" value={String(status?.conflictingMeasurements ?? 0)} />
      <Metric label="Omitted older measurements" value={String(status?.droppedExchanges ?? 0)} />
      <Metric label="Device cleanup" value={!session.fresh ? 'Not confirmed' : status?.control?.nominalAndBuffersRestored ? 'Confirmed idle' : 'Not idle'} />
    </View>
    {status?.connected ? <View style={s.wrap}>
      <ActionButton label="Check controls" kind="secondary" disabled={c.busy || !status.receiving || !status.commandPortAvailable}
        onPress={() => void c.command(1)} />
      <ActionButton label={session.unsettled ? 'Stop and disconnect' : 'Disconnect'} kind="secondary" disabled={c.busy}
        onPress={() => void c.disconnect()} />
    </View> : <ActionButton label="Connect Time Stick" disabled={!c.available || c.busy} onPress={() => void c.scan()} />}
    <Text accessibilityLiveRegion="polite" selectable style={s.body}>{status?.shutdownError || c.message}</Text>
    <Text style={s.body}>{c.transport === 'ncm' ? 'USB Ethernet carries timing control over IPv4. The selected wired interface must stay connected. The management endpoint is 169.254.100.1:50802.' : 'This firmware uses USB MIDI for control and Ethernet for PTP. An Ethernet adapter in phone Settings is not required.'} {session.dualRole ? `PTP uses IPv4 multicast and domain ${status?.control?.domain ?? 42}. Match the domain to the grandmaster. Time Stick uses fixed grandmaster IPv4 169.254.2.1 and follower IPv4 169.254.1.199; it does not request a DHCP lease for PTP.` : 'The current fixed reference profile uses IPv4 169.254.2.1, domain 42 and clock identity cc4792fffe000dd8, port 1 (DD8).'}</Text>
    <Text style={s.body}>{session.continuous ? 'Continuous PTP is supported by the connected firmware.' : 'Continuous PTP is not advertised by this firmware, so runs retain the 60-second limit.'} {session.dualRole ? 'Both roles are explicitly advertised. Stop and confirm cleanup before selecting the next role.' : session.grandmaster ? 'Hardware grandmaster mode is explicitly advertised by this firmware. Its snapshots contain T1/T4 and message counters.' : 'The current identified follower profile does not provide a grandmaster role switch.'} Compatible timing firmware supports app-controlled follower servos. Older firmware uses onboard PI. Configure PPS in its dedicated section. {status?.gnss?.availability === 'available' ? 'GNSS serial receive is available in the GNSS section.' : c.transport === 'ncm' ? 'GNSS monitoring is not exposed by the Ethernet timing protocol.' : 'GNSS serial receive requires advertised firmware support.'} Simulation settings do not configure the device.</Text>
  </Panel>;
}
