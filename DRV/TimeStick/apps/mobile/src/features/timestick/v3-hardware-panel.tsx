import { View } from 'react-native';
import { ActionButton, FormField, ToggleField } from '@/components/forms';
import { Text } from '@/components/text';
import { Choices, labStyles as s, Metric, Panel } from './components';
import { exportTimeStickFile } from './export';
import type { NetworkSnapshot } from './model';
import type { useV3Hardware } from './use-v3-hardware';
import { interfaceChoiceLabel, ipv4Addresses, isUnicastIPv4, V3_ENDPOINT, V3_FIXED_SERVO, v3Interfaces } from './v3-hardware';
import { unresolvedLifecycleStop } from './v3-lifecycle';

type Hardware = ReturnType<typeof useV3Hardware>;

export function V3DevicePanel({ hardware: h, snapshot }: { hardware: Hardware; snapshot: NetworkSnapshot | null }) {
  const interfaces = v3Interfaces(snapshot);
  const selected = interfaces.find((i) => i.name === h.draft.interfaceName);
  return <Panel title="Time Stick over IPv4" detail={`Direct TSV3 firmware service at ${V3_ENDPOINT}. This connection uses the selected interface.`}>
    <Choices label="Service protocol (advanced)" value={h.serviceProtocol}
      values={[{ value: 'v1', label: 'v1 finite service' }, { value: 'v2', label: 'v2 explicit START/STOP' }]}
      disabled={h.busy || h.running} onChange={(value) => void h.action(() => h.selectProtocol(value))} />
    <Text style={s.body}>Select the protocol installed on the device. Identification never tries another protocol automatically.</Text>
    {h.serviceProtocol === 'v2' ? <Text style={s.body}>V2 identifies the management service while timing is idle. READY supplies no clock sample or timing capability claim. Start explicitly requests timing acquisition.</Text> : null}
    {h.serviceProtocol === 'v2' && h.lifecycleStatus?.serviceRestartRequired ? <Text accessibilityLiveRegion="polite" style={s.body}>The v2 connection was closed. Restart the timing service, then choose Identify. A failed STOP remains unresolved.</Text> : null}
    {!h.available ? <Text style={s.body}>Direct Time Stick control requires the updated Time Card Studio native Apple build. This build retains simulation and profiles.</Text> : null}
    {interfaces.length ? <Choices label="Time Stick network interface" value={h.draft.interfaceName}
      values={interfaces.map((i) => ({ value: i.name, label: interfaceChoiceLabel(i) }))}
      onChange={h.selectInterface} disabled={h.busy || !!h.connection || !!h.management || h.running} /> :
      <Text style={s.body}>No available network interface is listed. Attach the Time Stick and refresh Diagnostics. An Ethernet entry confirms enumeration; a TSV3 response confirms access to the selected firmware service.</Text>}
    <Text style={s.body}>Choose the interface belonging to your Time Stick. An interface name alone does not identify the hardware.</Text>
    {interfaces.some((i) => i.type !== 'wired' && ipv4Addresses(i).length) ? <Text style={s.body}>An active IPv4 interface can appear here even when the OS wired path says unavailable. Match its address with the adapter’s Ethernet settings. Unclassified interfaces require your selection. The packet or service test checks reachability; VPN or routing policy can affect the result.</Text> : null}
    {selected && !ipv4Addresses(selected).length ? <Text style={s.body}>The selected interface has no usable IPv4 address yet. Check its Ethernet settings before identifying the service.</Text> : null}
    {h.localNetworkPreparationAvailable ? <>
      <ActionButton label="Prepare local network access" kind="secondary" disabled={h.busy || h.running || !!h.connection || !!h.management || !selected || !ipv4Addresses(selected).length}
        onPress={() => void h.action(h.prepareLocalNetwork)} />
      <Text style={s.body}>Use this step if the Mac cannot reach the adapter. macOS may ask to allow local network access. No timing request or clock command is sent. Choose Identify after answering any prompt.</Text>
      {h.localNetworkPreparation ? <>
        <Text selectable style={s.body}>{h.localNetworkPreparation.message}</Text>
        <ActionButton label="Export network preparation diagnostic" kind="secondary" disabled={h.busy || h.running}
          onPress={() => void h.action(async () => { await exportTimeStickFile('timestick-network-preparation.json', JSON.stringify(h.localNetworkPreparation, null, 2)); })} />
      </> : null}
    </> : null}
    {h.localUDPSendDiagnosticAvailable ? <>
      <ActionButton label="Check local UDP submission" kind="secondary" disabled={h.busy || h.running || !!h.connection || !!h.management || !selected || !ipv4Addresses(selected).length}
        onPress={() => void h.action(h.diagnoseLocalUDPSend)} />
      <Text style={s.body}>Compares two socket modes with at most two one-byte packets. No timing or clock command is sent. Submission alone does not confirm delivery or permission.</Text>
      {h.localUDPSendDiagnostic ? <>
        <Text selectable style={s.body}>Recorded interface: {h.localUDPSendDiagnostic.interfaceName}</Text>
        {h.localUDPSendDiagnostic.modes.map((mode) => <Text selectable key={mode.mode} style={s.body}>
          {mode.mode}: {mode.sendReturnedOneByte ? 'one byte submitted locally' : `stopped at ${mode.stoppedAt ?? 'socket setup'}`}{mode.operations.find((op) => op.name === 'send')?.errorNumber ? ` (errno ${mode.operations.find((op) => op.name === 'send')?.errorNumber})` : ''}.
        </Text>)}
        {h.localUDPSendDiagnostic.stoppedReason ? <Text selectable style={s.body}>{h.localUDPSendDiagnostic.stoppedReason}</Text> : null}
        <ActionButton label="Export UDP submission diagnostic" kind="secondary" disabled={h.busy || h.running}
          onPress={() => void h.action(async () => { await exportTimeStickFile('timestick-local-udp-submission.json', JSON.stringify(h.localUDPSendDiagnostic, null, 2)); })} />
      </> : null}
    </> : null}
    {h.localNetworkPathDiagnosticAvailable ? <>
      <ActionButton label="Inspect local network path" kind="secondary" disabled={h.busy || h.running || !!h.connection || !!h.management || !selected || !ipv4Addresses(selected).length}
        onPress={() => void h.action(h.diagnoseLocalNetworkPath)} />
      <Text style={s.body}>Observes Apple’s network path for the selected interface for up to eight seconds. No application payload or timing command is sent.</Text>
      {h.localNetworkPathDiagnostic ? <>
        <Text selectable style={s.body}>{h.localNetworkPathDiagnostic.message}</Text>
        <ActionButton label="Export local network path diagnostic" kind="secondary" disabled={h.busy || h.running}
          onPress={() => void h.action(async () => { await exportTimeStickFile('timestick-local-network-path.json', JSON.stringify(h.localNetworkPathDiagnostic, null, 2)); })} />
      </> : null}
    </> : null}
    {h.localSourcePathDiagnosticAvailable ? <>
      <ActionButton label="Inspect bound IPv4 path" kind="secondary" disabled={h.busy || h.running || !!h.connection || !!h.management || !selected || !ipv4Addresses(selected).includes(h.draft.localIPv4)}
        onPress={() => void h.action(h.diagnoseLocalSourcePath)} />
      <Text style={s.body}>Observes a UDP connection bound to {h.draft.localIPv4 || 'the selected local IPv4 address'} for up to eight seconds. This binds a source address, not a Network.framework interface. No application payload is sent.</Text>
      {h.localSourcePathDiagnostic ? <>
        <Text selectable style={s.body}>{h.localSourcePathDiagnostic.message}</Text>
        <ActionButton label="Export bound IPv4 path diagnostic" kind="secondary" disabled={h.busy || h.running}
          onPress={() => void h.action(async () => { await exportTimeStickFile('timestick-bound-ipv4-path.json', JSON.stringify(h.localSourcePathDiagnostic, null, 2)); })} />
      </> : null}
    </> : null}
    {h.serviceProtocol === 'v2' ? <FormField label="V2 control source IPv4" value={h.draft.localIPv4}
      editable={!h.busy && !h.running && !h.management} autoCapitalize="none" autoCorrect={false}
      hint="Use the exact IPv4 assigned to the selected interface."
      onChangeText={(value) => h.setDraft((current) => ({ ...current, localIPv4: value.trim() }))} /> : null}
    <ActionButton label={h.connection || h.management ? 'Recheck Time Stick identity' : 'Identify Time Stick'} loading={h.busy && !h.running}
      disabled={!h.available || !selected || !ipv4Addresses(selected).length || h.running}
      onPress={() => void h.action(h.identify)} />
    {h.error ? <View accessibilityLiveRegion="polite" style={s.message}><Text selectable style={s.body}>{h.error}</Text></View> : null}
    {h.serviceProtocol === 'v1' && h.status?.identifyReportAvailable ? <>
      <Text style={s.body}>{h.status.lastIdentifyFailurePhase ? `Last Identify failed during ${h.status.lastIdentifyFailurePhase}.` : 'Latest Identify succeeded.'} The report includes request bytes, send counts and correlated replies. Interface addresses are observed candidates, not proof of packet delivery.</Text>
      <ActionButton label="Export Identify diagnostic" kind="secondary" icon="share-outline" disabled={h.busy || h.running}
        onPress={() => void h.action(async () => { const file = await h.exportIdentify(); await exportTimeStickFile(file.fileName, file.json); })} />
    </> : null}
    {h.management ? <>
      <View style={s.wrap}><Metric label="Management protocol" value={h.management.protocolName} /><Metric label="Device reports" value="READY" /></View>
      <Text selectable style={s.body}>{h.management.interfaceName} · {h.management.localControlIPv4}</Text>
      <Text style={s.body}>Timing has not been acquired by this identification. Actual timing capabilities are checked after an explicit Start. READY is not independent proof of hardware restoration.</Text>
    </> : null}
    {!h.connection && !h.management ? <Text style={s.body}>If Ethernet appears but identification times out, the attached firmware may not expose the selected protocol, or its finite service session may have expired. Opening this page does not install firmware or start a timing run.</Text> : null}
    {h.connection ? <>
      <View style={s.wrap}><Metric label="Verified protocol" value={h.connection.protocol} /><Metric label="Interface" value={h.connection.interfaceName} /></View>
      <View style={s.wrap}><Metric label="Capability mask" value={String(h.connection.rawCapabilities)} /><Metric label="Firmware run limit" value={`${h.connection.maximumRunSeconds} s`} /></View>
      <Text style={s.body}>Clock read: {h.capabilities.clockRead ? 'advertised' : 'unavailable'} · Clock set: {h.capabilities.clockSet ? 'advertised' : 'unavailable'} · Frequency: {h.capabilities.frequencyAdjust ? 'advertised' : 'unavailable'}.</Text>
      <Text style={s.body}>Receive timestamps: {h.capabilities.receiveTimestamps ? 'advertised' : 'unavailable'} · Transmit timestamps: {h.capabilities.transmitTimestamps ? 'advertised' : 'unavailable'}.</Text>
      <Text selectable style={s.strong}>{h.clock ? `${h.clock.seconds}.${String(h.clock.nanoseconds).padStart(9, '0')}` : 'No hardware clock sample yet'}</Text>
      <Text style={s.body}>Hardware clock values are shown without assuming UTC. Reading a clock does not establish synchronization.</Text>
      <ActionButton label="Read hardware clock" kind="secondary" disabled={h.busy || h.running || !h.capabilities.clockRead} onPress={() => void h.action(h.readClock)} />
      <ActionButton label="Disconnect timing service" kind="secondary" disabled={h.busy || h.running} onPress={() => void h.action(h.disconnect)} />
    </> : null}
    {h.serviceProtocol === 'v2' && (h.management || h.lifecycleStatus) ? <ActionButton label="Disconnect v2 service" kind="secondary"
      disabled={h.busy || h.running} onPress={() => void h.action(h.disconnect)} /> : null}
    <View style={s.message}>
      <Text style={s.strong}>Real Ethernet packet check</Text>
      <Text style={s.body}>Works without the TSV3 timing service. Sends diagnostic Sync packets over the explicitly selected interface to a receiver on the cable. It does not run a servo, provide hardware timestamps or act as a grandmaster.</Text>
      {h.available && !h.packetDiagnosticAvailable ? <Text style={s.body}>The Mac app cannot bind privileged UDP port 319 for this packet-only check. Hardware clock access and the firmware-backed PI follower use the timing service and remain available when the device advertises them.</Text> : null}
      <FormField label="Packet receiver IPv4" value={h.draft.peerIPv4} editable={!h.busy && !h.running}
        autoCapitalize="none" autoCorrect={false} placeholder="IPv4 of the connected reference or peer"
        onChangeText={(value) => h.setDraft((current) => ({ ...current, peerIPv4: value.trim() }))} />
      <ActionButton label="Send 10 IPv4 test packets" kind="secondary"
        disabled={!h.packetDiagnosticAvailable || h.busy || h.running || !selected || !ipv4Addresses(selected).length || !isUnicastIPv4(h.draft.peerIPv4)}
        onPress={() => void h.action(() => h.packetCheck())} />
      <ActionButton label="Extended check: 60 packets, up to 120 s" kind="secondary"
        disabled={!h.packetDiagnosticAvailable || h.busy || h.running || !selected || !ipv4Addresses(selected).length || !isUnicastIPv4(h.draft.peerIPv4)}
        onPress={() => void h.action(() => h.packetCheck('extended'))} />
      <Text style={s.body}>The extended check keeps the same identity and sequence stream when the selected interface temporarily loses its IPv4 address. Waiting pauses packet attempts, up to the time limit. Keep Time Card Studio in the foreground; Stop ends the check.</Text>
      <Text style={s.body}>A local send confirms submission only. Check the peer capture to prove reception. Export the hardware report after the check for its interface and packet evidence.</Text>
    </View>
    <Text style={s.body}>PPS, GNSS, grandmaster mode and alternative hardware servos are not exposed by this Time Stick bridge. TSV3 capability bits do not represent those features.</Text>
  </Panel>;
}

export function V3FollowerPanel({ hardware: h }: { hardware: Hardware }) {
  const d = h.draft, disabled = h.running || h.busy;
  const update = (key: keyof typeof d, value: string | number | boolean) => h.setDraft((current) => ({ ...current, [key]: value }));
  const numberField = (key: 'masterPort' | 'domain' | 'seconds', label: string, hint: string) =>
    <FormField label={label} hint={hint} value={Number.isFinite(d[key]) ? String(d[key]) : ''}
      editable={!disabled} keyboardType="number-pad" autoCorrect={false}
      onChangeText={(value) => update(key, /^\d+$/.test(value) ? Number(value) : NaN)} />;
  return <Panel title="Hardware PTP follower" detail="A bounded, foreground, two-step UDP/IPv4 E2E run against one explicitly selected master. Measurements use the Time Stick’s hardware timestamps.">
    <Text style={s.body}>Native integer PI: Kp {V3_FIXED_SERVO.kp}, Ki {V3_FIXED_SERVO.ki}; correction limited to the lesser of the device limit and ±100,000 ppb, with a maximum 10,000 ppb change per update. Draft servo settings below do not change these gains.</Text>
    {h.serviceProtocol === 'v2' ? <Text style={s.body}>{h.management ? 'Start requests a bounded timing run. The native follower proceeds only after actual acquisition and timing-capability checks.' : 'Identify management READY in Device before requesting a timing run.'}</Text> : !h.connection ? <Text style={s.body}>Identify the Time Stick service in Device before starting.</Text> : !h.capabilities.follower ?
      <Text style={s.body}>This firmware does not advertise all five operations required by the follower. Clock and receive-only diagnostics do not enable frequency control or hardware transmission.</Text> : null}
    <FormField label="Local Time Stick IPv4" value={d.localIPv4} editable={!disabled} autoCapitalize="none" autoCorrect={false}
      placeholder="IPv4 on the selected interface" onChangeText={(v) => update('localIPv4', v.trim())} />
    <FormField label="Local Time Stick MAC" value={d.localMAC} editable={!disabled} autoCapitalize="none" autoCorrect={false}
      placeholder="00:00:00:00:00:00" hint="Use the actual Ethernet MAC of the attached Time Stick." onChangeText={(v) => update('localMAC', v.trim())} />
    <ActionButton label="Use current interface addresses" kind="secondary" disabled={disabled || !d.interfaceName} onPress={h.useInterfaceAddresses} />
    <FormField label="Master IPv4" value={d.peerIPv4} editable={!disabled} autoCapitalize="none" autoCorrect={false}
      placeholder="Master on the Ethernet cable" onChangeText={(v) => update('peerIPv4', v.trim())} />
    <FormField label="Master Ethernet MAC" value={d.peerMAC} editable={!disabled} autoCapitalize="none" autoCorrect={false}
      placeholder="00:00:00:00:00:00" onChangeText={(v) => update('peerMAC', v.trim())} />
    <FormField label="Master clock identity" value={d.masterClockIdentity} editable={!disabled} autoCapitalize="none" autoCorrect={false}
      maxLength={16} placeholder="16 hexadecimal characters" hint="Copy the clock identity from the master. This is not its Ethernet MAC."
      onChangeText={(v) => update('masterClockIdentity', v.trim())} />
    {numberField('masterPort', 'Master PTP port identity', 'PTP port identity 1 to 65534, normally 1. UDP ports 319/320 are fixed.')}
    {numberField('domain', 'Hardware PTP domain', '0 to 127. Must match the selected master.')}
    {numberField('seconds', 'Maximum run duration (seconds)', '5 to 30 seconds. Firmware expiry, a timestamp fault or leaving the foreground can end it sooner.')}
    <ToggleField label="Initialize the hardware clock epoch" value={d.initializeEpoch} disabled={disabled}
      caption="Permits clock steps during acquisition, clears stale event history and then applies PI frequency corrections. Turning this off requires a suitable existing clock epoch."
      onValueChange={(v) => update('initializeEpoch', v)} />
    {h.errors.length ? <Text style={s.body}>{h.errors.join('\n')}</Text> : null}
    <ActionButton label={h.serviceProtocol === 'v2' ? 'Start v2 timing and PI follower' : 'Start hardware PI follower'} icon="play-circle-outline" disabled={disabled || !h.canStart || !!h.errors.length}
      onPress={() => void h.action(h.start)} />
    <Text style={s.body}>The master must send Sync and Follow_Up and respond to Delay_Req. Keep this Time Stick workspace open. This run is a follower; no software timestamp fallback is used.</Text>
  </Panel>;
}

export function V3RunPanel({ hardware: h }: { hardware: Hardware }) {
  const status = h.status;
  const packetCheck = status?.kind === 'packet_diagnostic';
  return <Panel title={packetCheck ? 'Ethernet packet check' : 'Hardware session'} detail={packetCheck ? 'Local packet submission only. The peer capture verifies reception; this check produces no timing or synchronization measurement.' : 'Graphs contain only measurements returned by the native follower. No lock or accuracy verdict is inferred.'}>
    <Text accessibilityLiveRegion="polite" style={s.strong}>{status?.stage || 'No hardware run yet'}</Text>
    <View style={s.wrap}><Metric label="Run state" value={status?.state ?? 'idle'} /><Metric label={packetCheck ? 'Packets submitted' : 'Measured exchanges'} value={packetCheck ? `${status.packetsSubmitted ?? 0} / ${status.packetsRequested ?? 0}` : String(status?.samples.length ?? 0)} /></View>
    {h.running ? <ActionButton label={status?.state === 'stopping' ? 'Stopping hardware run' : 'Stop hardware run'} kind="danger" icon="stop-circle-outline"
      disabled={h.busy || status?.state === 'stopping'} onPress={() => void h.action(h.stop)} /> : null}
    {status?.restorationExplanation ? <Text selectable style={s.body}>{status.restorationExplanation}</Text> : null}
    {status?.error ? <Text selectable style={s.body}>{status.error}</Text> : null}
    {h.lifecycleStatus && !packetCheck ? <Text selectable style={s.body}>{unresolvedLifecycleStop(h.lifecycleStatus)
      ? 'STOP remains unresolved. Closing the socket does not establish hardware restoration. Retain the report before taking recovery action.'
      : h.lifecycleStatus.stop?.serviceReportedReady ? 'The service reported READY after STOP. This is separate from the frequency readback above and is not independent hardware cleanup verification.'
        : 'No completed STOP report is available for this run.'}</Text> : null}
    {!packetCheck ? <Text style={s.body}>Stopping requests cancellation. Read the native restoration result before assuming the initial frequency was restored; cancellation, disconnection or firmware expiry can leave it unverified. The initial clock epoch is not restored.</Text> : null}
    <ActionButton label="Export raw hardware report" kind="secondary" icon="share-outline" disabled={!h.available || h.busy || h.running || !status?.reportAvailable}
      onPress={() => void h.action(async () => { const file = await h.exportRun(); await exportTimeStickFile(file.fileName, file.json); })} />
    <Text style={s.body}>The report includes packet receipts, clock timestamps and network identifiers. Host timing fields use elapsed nanoseconds from the report’s first host event; hardware and PTP timestamps retain their original values. It stays local until you choose a sharing destination.</Text>
  </Panel>;
}
