import { isDesktop } from '@/utils/desktop';
import { useEffect, useState } from 'react';
import { Linking, Switch, TextInput, View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { Choices, Metric, Panel, labStyles as s } from './components';
import { nativeTimeStick } from './native';
import { defaultClockPulseOptions, defaultPulseFields, pulseOptionsFromFields, pulseOutputSelectable, pulseStartHint, validateClockPulseOptions, type ClockBridgeDirection, type ClockBridgeStatus } from './clock-bridge';
import type { MIDITimingController } from './use-midi-timing';

export function ClockBridgePanel({ controller: c }: { controller: MIDITimingController }) {
  const [status, setStatus] = useState<ClockBridgeStatus | null>(null);
  const [direction, setDirection] = useState<ClockBridgeDirection>('fromStick');
  const [selected, setSelected] = useState(defaultClockPulseOptions);
  const [fields, setFields] = useState(defaultPulseFields);
  const [customizing, setCustomizing] = useState(false);
  const options = pulseOptionsFromFields(selected, fields);
  const [busy, setBusy] = useState(false), [error, setError] = useState<string>();
  const [previewMessage, setPreviewMessage] = useState<string>();
  const [flashError, setFlashError] = useState<string>();
  const androidFlash = !!nativeTimeStick?.clockRequestFlashPermission;
  const available = !!nativeTimeStick?.clockBridgeStart;
  useEffect(() => {
    let alive = true, pending = false;
    const read = async () => {
      if (pending || !nativeTimeStick?.clockBridgeStatus) return;
      pending = true;
      try { const value = await nativeTimeStick.clockBridgeStatus(); if (alive) setStatus(value); }
      catch (e) { if (alive) setError(e instanceof Error ? e.message : String(e)); }
      finally { pending = false; }
    };
    void read(); const timer = setInterval(() => void read(), 500);
    return () => { alive = false; clearInterval(timer); void nativeTimeStick?.clockBridgeStop?.().catch(() => {}); };
  }, []);
  const run = async (action: () => Promise<ClockBridgeStatus> | undefined) => {
    setBusy(true); setError(undefined); setPreviewMessage(undefined);
    try { const value = await action(); if (value) setStatus(value); }
    catch (e) { setError(e instanceof Error ? e.message : String(e)); }
    finally { setBusy(false); }
  };
  const connected = c.transport === 'midi' && c.status?.connected && c.status.commandPortAvailable;
  const active = status?.active === true, playing = status?.pulses.active === true;
  const hardwareActive = c.status?.mayOwnActiveRun || c.status?.control?.armed;
  const invalid = validateClockPulseOptions(options);
  const toggleOutput = async (key: 'audio' | 'vibration' | 'flashlight', enabled: boolean) => {
    setError(undefined); setPreviewMessage(undefined);
    if (key === 'flashlight') setFlashError(undefined);
    if (key === 'flashlight' && enabled && nativeTimeStick?.clockRequestFlashPermission) {
      if (c.connectionBusy) {
        setFlashError('Wait for the Time Stick connection to finish, then tap Flashlight pulse again.');
        return;
      }
      setBusy(true);
      try {
        await nativeTimeStick.clockRequestFlashPermission();
      } catch (e) {
        setFlashError(e instanceof Error ? e.message : String(e));
        return;
      } finally { setBusy(false); }
    }
    setSelected(old => ({ ...old, [key]: enabled }));
  };
  const preview = async () => {
    setBusy(true); setError(undefined); setPreviewMessage(undefined);
    try {
      await nativeTimeStick!.clockPulsePreview!(options);
      setPreviewMessage(androidFlash && options.flashlight ? 'Flashlight command sent. Check the camera light on the back of your phone.' : options.audio ? 'Local check finished. The audio output reported playback.' : 'Local check finished. Check whether you saw or felt the pulse.');
    } catch (e) { setPreviewMessage(e instanceof Error ? e.message : String(e)); }
    finally { setBusy(false); }
  };
  const numeric = (key: keyof typeof defaultPulseFields, label: string) =>
    <View key={key} style={{ gap: 4 }}><Text style={s.body}>{label}</Text><TextInput accessibilityLabel={label}
      value={fields[key]} editable={!playing && !busy}
      inputMode="decimal" onChangeText={(text) => setFields((old) => ({ ...old, [key]: text }))}
      onBlur={() => setFields((old) => old[key].trim() ? old : { ...old, [key]: defaultPulseFields[key] })}
      style={{ borderWidth: 1, borderColor: '#BAC7C0', backgroundColor: '#FFFFFF', borderRadius: 8, padding: 10, color: '#173D2B', minWidth: 100 }} /></View>;
  const outputs = <>
    {(['audio', 'vibration', 'flashlight'] as const).map(key => {
      const selectable = pulseOutputSelectable(key, status?.pulses.capabilities, androidFlash);
      const label = key === 'audio' ? 'Audio pulse' : key === 'vibration' ? 'Vibration' :
        androidFlash ? 'Flashlight pulse' : 'Flashlight (best effort)';
      return <View key={key} style={{ flexDirection: 'row', alignItems: 'center', gap: 12 }}>
        <Switch accessibilityLabel={`${key} pulse`} value={options[key]}
          disabled={busy || playing || !selectable} onValueChange={value => void toggleOutput(key, value)} />
        <Text style={[s.body, { flex: 1 }]}>{label}{!selectable && status ? ' · Unavailable' : ''}</Text>
      </View>;
    })}
    {androidFlash && status?.pulses.flashPermission === false && !flashError ?
      <Text style={s.body}>{c.status?.connected || active
        ? 'Stop timing and disconnect in Time Card Studio before granting camera access. You can leave the USB cable attached.'
        : 'Turn on Flashlight pulse and allow camera access to use the rear light. No photos are taken.'}</Text> : null}
    {flashError ? <Text accessibilityLiveRegion="polite" style={s.body}>{flashError}</Text> : null}
    {flashError && status?.pulses.flashPermission === false && !c.status?.connected && !active && !playing ?
      <ActionButton label="Open app settings" kind="secondary" disabled={busy || c.connectionBusy}
        onPress={() => void Linking.openSettings().catch(() => setFlashError('Open Android Settings, then Apps, Time Card Studio, Permissions and Camera.'))} /> : null}
  </>;
  const localTest = nativeTimeStick?.clockPulsePreview ? <>
    <ActionButton label="Test one local pulse" kind="secondary" disabled={busy || active || !status || !!invalid} onPress={() => void preview()} />
    <Text style={s.body}>With the bridge stopped, select one output at a time to test this device. This check does not need a Time Stick and is not synchronized. Audio uses media volume.</Text>
    {previewMessage ? <Text accessibilityLiveRegion="polite" style={s.body}>{previewMessage}</Text> : null}
  </> : null;
  return <Panel title="Precision clock and pulses" detail="Bridge Time Stick seconds to a clock inside Time Card Studio, or discipline the Time Stick clock from this device.">
    {!available ? <Text style={s.body}>Available in the installed Time Card Studio apps with clock-bridge firmware.</Text> : <>
      {androidFlash ? <>{outputs}{localTest}</> : null}
      <Choices label="Clock direction" value={direction} disabled={active || busy} values={[
        { value: 'fromStick', label: 'Time Stick to Time Card Studio' }, { value: 'toStick', label: 'Device to Time Stick' },
      ]} onChange={setDirection} />
      <Text style={s.body}>{direction === 'fromStick'
        ? 'Start PTP first. Time Card Studio follows the Time Stick clock without changing the device system clock. Pulse boundaries use the source clock’s time scale.'
        : 'Stop PTP and PPS/serial first. This device’s system UTC becomes the reference for a separate Time Stick clock session. The system time itself is not adjusted.'}</Text>
      <View style={s.wrap}><Metric label="Bridge" value={status?.state ?? 'Idle'} />
        <Metric label="Clock mapping uncertainty" value={!active || status?.estimatedUncertaintyNs === undefined ? 'Waiting' : `${(status.estimatedUncertaintyNs / 1000).toFixed(1)} µs`} />
        <Metric label="Clock transport" value={!active ? 'Idle' : status?.clockTransport === 'usbPTM' ? 'USB PTM' : 'USB MIDI'} />
        <Metric label="Observations" value={String(status?.samples ?? 0)} />
        {active && status?.hostOffsetNs !== undefined ? <Metric label="Host minus Time Stick" value={`${(status.hostOffsetNs / 1000).toFixed(2)} µs`} /> : null}
        {active && status?.fitResidualNs !== undefined ? <Metric label="Fit residual" value={`${(status.fitResidualNs / 1000).toFixed(3)} µs`} /> : null}
        {active && status?.roundTripNs !== undefined ? <Metric label="USB round trip" value={`${(status.roundTripNs / 1e6).toFixed(2)} ms`} /> : null}
      </View>
      {status?.ptm ? <View style={{ gap: 6 }}>
        <View style={s.wrap}><Metric label="PTM capture" value={status.ptm.state} />
          {isDesktop() && <>
            <Metric label="Time Stick clock" value={status.ptm.clockReady === undefined ? 'Unknown' : status.ptm.clockReady ? 'Ready' : 'Not ready'} />
            <Metric label="USB link delay" value={status.ptm.calibrated === undefined ? 'Unknown' : status.ptm.calibrated ? 'Calibrated' : 'Not calibrated'} />
          </>}
          {status.ptm.valid && status.ptm.captureWindowNs !== undefined
            ? <Metric label="Device capture window" value={`${(status.ptm.captureWindowNs / 1000).toFixed(3)} µs`} /> : null}
        </View>
        <Text style={s.body}>{!active
          ? 'Synchronize to use host PTM on a supported Mac or Windows USB controller. Other connections use MIDI clock observations.'
          : status.ptm.hostCorrelated
          ? 'USB PTM correlates the Time Stick clock with the host’s monotonic clock. This mapping drives synchronization and pulse scheduling. The estimated uncertainty includes the host reference and device capture. Absolute accuracy requires an independent reference.'
          : 'Firmware 73 can report a bounded capture of the Time Stick clock and USB counter. Host PTM requires a supported Mac or Windows USB controller. This session uses MIDI clock observations until host PTM is available on a new synchronization session.'}</Text>
        {status.ptmError ? <Text style={s.body}>PTM capture unavailable: {status.ptmError}</Text> : null}
        {status.hostPTMError ? <Text style={s.body}>Host PTM unavailable: {status.hostPTMError}</Text> : null}
      </View> : null}
      {active && status?.clock ? <Text style={s.body}>{status.sourceScale}: {status.clock.seconds}.{String(status.clock.nanoseconds).padStart(9, '0')}</Text> : null}
      <View style={s.wrap}>
        <ActionButton label="Synchronize clocks" disabled={busy || active || !connected || (direction === 'toStick' && !!hardwareActive)}
          onPress={() => void run(() => nativeTimeStick?.clockBridgeStart?.(direction))} />
        <ActionButton label="Stop bridge" kind="secondary" disabled={busy || !active}
          onPress={() => void run(() => nativeTimeStick?.clockBridgeStop?.())} />
      </View>
      {!androidFlash ? outputs : null}
      <Text style={s.body}>{Number.isFinite(options.durationMs) ? `Pulse duration: ${options.durationMs} ms.` : 'Enter a valid pulse duration.'} {options.audioAdvanceMs === 0 && options.vibrationAdvanceMs === 0 && options.flashlightAdvanceMs === 0 ? 'Calibration: 0 ms.' : 'Custom calibration.'}</Text>
      <ActionButton kind="secondary" label={customizing ? 'Hide timing settings' : 'Adjust timing'} disabled={busy || playing || (customizing && !!invalid && (selected.audio || selected.vibration || selected.flashlight))} onPress={() => setCustomizing(!customizing)} />
      {customizing ? <><View style={s.wrap}>{numeric('durationMs', 'Pulse duration (ms)')}
        {options.audio ? numeric('audioAdvanceMs', 'Audio calibration (ms)') : null}
        {options.vibration ? numeric('vibrationAdvanceMs', 'Vibration calibration (ms)') : null}
        {options.flashlight ? numeric('flashlightAdvanceMs', 'Flashlight calibration (ms)') : null}</View>
        <ActionButton label="Restore timing defaults" kind="secondary" disabled={busy || playing} onPress={() => setFields(defaultPulseFields)} /></> : null}
      <Text style={s.body}>Positive calibration advances the pulse. Audio also compensates for reported output latency. Use a speaker or wired output. Keep this panel and Time Card Studio open. Pulses stop on interruption or loss of clock confidence.</Text>
      {!androidFlash ? localTest : null}
      {!playing ? <Text accessibilityLiveRegion="polite" style={s.body}>{invalid ?? pulseStartHint(!!connected, active, !!status?.locked, direction, !!hardwareActive, options)}</Text> : null}
      <View style={s.wrap}>
        <ActionButton label="Start second pulses" disabled={busy || playing || !status?.locked || !!invalid}
          onPress={() => void run(() => nativeTimeStick?.clockPulseStart?.(options))} />
        <ActionButton label="Stop pulses" kind="secondary" disabled={busy || !playing}
          onPress={() => void run(() => nativeTimeStick?.clockPulseStop?.())} />
      </View>
      {playing ? <Text style={s.body}>{status?.pulses.scheduled} pulses scheduled{options.audio ? ` · ${status?.pulses.sampleRate} Hz audio · ${status?.pulses.audioPresentationLatencyMs == null ? 'output latency unmeasured' : status.pulses.audioPresentationLatencyMs.toFixed(2) + ' ms reported output latency'}` : ''}{options.audio && status?.pulses.audioPlayedBack !== undefined ? ` · ${status.pulses.audioPlayedBack} audio pulses played` : ''}</Text> : null}
      {playing && options.audio && status?.pulses.audioEstimated ?
        <Text style={s.body}>Audio timing is estimated from playback progress. This route has no stable presentation timestamp yet.</Text> : null}
      {playing && options.vibration && status?.pulses.hapticMisses !== undefined ?
        <Text style={s.body}>Vibration commands: {status.pulses.hapticStarts} · Missed deadlines: {status.pulses.hapticMisses}</Text> : null}
      {playing && options.vibration && status?.pulses.hapticFinished !== undefined ? <Text style={s.body}>Haptic starts accepted: {status.pulses.hapticStarts} · Completed: {status.pulses.hapticFinished}</Text> : null}
      {playing && options.flashlight && status?.pulses.torchOnCommands !== undefined ? <Text style={s.body}>Torch on commands: {status.pulses.torchOnCommands} · Missed flash deadlines: {status.pulses.torchMisses}</Text> : null}
      <Text style={s.body}>USB observations estimate clock alignment. Actual sound, vibration and light onset require external measurement; audio sample resolution is not an accuracy guarantee. Flashlight pulses once per second{androidFlash ? ' at the phone’s default brightness' : ' at low brightness'}.</Text>
    </>}
    {error ? <Text accessibilityLiveRegion="polite" style={s.body}>{error}</Text> : null}
    {status?.error && status.error !== error ? <Text accessibilityLiveRegion="polite" style={s.body}>{status.error}</Text> : null}
    {status?.pulseError && status.pulseError !== error && status.pulseError !== status.error ?
      <Text accessibilityLiveRegion="polite" style={s.body}>{status.pulseError}</Text> : null}
  </Panel>;
}
