import { useState } from 'react';
import { Platform, View } from 'react-native';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { defaultPPSEdge, ppsEdgeChoices, ppsEdgeLabel } from '../../../../../packages/timestick-client/pps-polarity';
import { Choices, Metric, Panel, labStyles as s } from './components';
import type { GNSSCommand } from './gnss';
import type { MIDITimingController } from './use-midi-timing';
import { PPSCapturePanel } from './pps-capture-panel';
import type { PPSCaptureController } from './use-pps-capture';

export function PPSPanel({ controller: c, capture }: { controller: MIDITimingController; capture: PPSCaptureController }) {
  const [mode, setMode] = useState<'output' | 'input' | 'off'>(Platform.OS === 'android' ? 'input' : 'output');
  const [connector, setConnector] = useState<'ufl' | 'gnss-header'>('ufl');
  const [polarity, setPolarity] = useState<'0' | '1'>(defaultPPSEdge);
  const [commandFailure, setCommandFailure] = useState<{ sessionID?: string; message: string } | null>(null);
  const sessionID = c.status?.sessionID;
  const io = c.status?.connected ? c.status.gnss : undefined, pps = io?.pps;
  const supported = io?.availability === 'available' && io.sharedControls;
  const fresh = io?.statusAgeSeconds !== undefined && io.statusAgeSeconds >= 0 && io.statusAgeSeconds < 3;
  const busy = c.busy || c.status?.commandBusy;
  const clockRunning = c.status?.control?.armed && c.status.control.phase === 2;
  const inputActive = !!clockRunning && !!c.status?.receiving && fresh && pps?.mode === 'input' && !pps.fault;
  const canSend = !!c.status?.connected && c.status.receiving && c.status.commandPortAvailable && !busy;
  const failure = io?.error || (io && commandFailure?.sessionID === sessionID ? commandFailure?.message : undefined);
  const send = (options: GNSSCommand) => {
    setCommandFailure(null);
    void c.gnssCommand(options, message => setCommandFailure({ sessionID, message }));
  };
  const caption = !fresh || !pps ? 'Not confirmed' : pps.fault ? 'Device fault' : pps.mode === 'off' ? 'Off'
    : `${pps.mode === 'output' ? 'Output' : 'Input'} · ${pps.connector === 'ufl' ? 'U.FL' : 'GNSS header'} · ${ppsEdgeLabel(pps.mode, pps.polarity)}`;
  return <Panel title="PPS" detail="One pulse per second, using the Time Stick clock.">
    <Choices<'output' | 'input' | 'off'> label="Direction" value={mode} disabled={!!busy} values={[
      { value: 'output', label: 'Output' }, { value: 'input', label: 'Input' }, { value: 'off', label: 'Off' },
    ]} onChange={setMode} />
    {mode !== 'off' ? <>
      <Choices label="Connector" value={connector} disabled={!!busy} values={[
        { value: 'ufl', label: 'U.FL' }, { value: 'gnss-header', label: 'GNSS header' },
      ]} onChange={setConnector} />
      <Choices label={mode === 'input' ? 'Capture edge' : 'Output edge'} value={polarity} disabled={!!busy}
        values={ppsEdgeChoices(mode)} onChange={setPolarity} />
    </> : null}
    <View style={s.wrap}><Metric label="Device setting" value={caption} />
      {fresh && pps?.mode === 'input' ? <Metric label="Captured pulses" value={String(pps.observedCaptures)} /> : null}
    </View>
    <View style={s.wrap}>
      {supported ? <ActionButton label="Apply PPS" disabled={!canSend || !!pps?.fault || (mode !== 'off' && !clockRunning)}
        onPress={() => send({ operation: 'pps', mode, connector, polarity: polarity === '1' ? 1 : 0 })} /> :
        <ActionButton label="Check PPS support" kind="secondary" disabled={!canSend || c.transport !== 'midi'}
          onPress={() => send({ operation: 'identify' })} />}
      {io?.mayOwnIO || io?.mayOwnRX ? <ActionButton label="Stop PPS / serial" kind="secondary" disabled={!!busy || !c.status?.commandPortAvailable}
        onPress={() => send({ operation: 'stop' })} /> : null}
    </View>
    {!clockRunning && mode !== 'off' ? <Text style={s.body}>Start PTP to enable the hardware clock, then apply PPS.</Text> : null}
    <Text style={s.body}>Apply confirms the device setting. U.FL and the GNSS header share direction controls. Stopping PTP or leaving Time Card Studio releases PPS and serial.</Text>
    {io?.availability === 'unsupported' || (io?.availability === 'available' && !io.sharedControls) ? <Text style={s.body}>Update timing firmware to use PPS controls.</Text> : null}
    {failure ? <Text accessibilityLiveRegion="polite" style={s.body}>{failure}</Text> : null}
    {mode === 'input' || inputActive || !!capture.live?.samples.length
      ? <PPSCapturePanel capture={capture} inputActive={inputActive} exchanges={c.status?.exchanges} /> : null}
  </Panel>;
}
