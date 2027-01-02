import { View } from 'react-native';
import { Text } from '@/components/text';
import { ToggleField } from '@/components/forms';
import { Choices, labStyles as s, Numeric, Panel } from './components';
import { TimeStickConfig } from './model';

export type SettingSection = 'pps' | 'gnss' | 'ptp' | 'servo';
export function TimeStickSettings({ section, config: c, onChange }: { section: SettingSection; config: TimeStickConfig; onChange: (c: TimeStickConfig) => void }) {
  function patch<K extends keyof TimeStickConfig>(key: K, value: Partial<TimeStickConfig[K]>) {
    onChange({ ...c, [key]: { ...(c[key] as object), ...(value as object) } });
  }
  if (section === 'pps') return <>
    <Panel title="PPS output" detail="Draft pin configuration. Physical pulse width, phase and polarity require a confirmed board pin map and firmware API.">
      <ToggleField label="Enable output" caption="Simulation output is gated by lock and the holdover policy." value={c.pps.outputEnabled} onValueChange={(outputEnabled) => patch('pps', { outputEnabled })} />
      <Numeric label="Pulse width (ns)" value={c.pps.pulseWidthNs} onChange={(pulseWidthNs) => patch('pps', { pulseWidthNs })} hint="1 to 999,999,999 ns within a one-second period." />
      <Numeric label="Phase offset (ns)" value={c.pps.phaseNs} onChange={(phaseNs) => patch('pps', { phaseNs })} />
      <Choices label="Output polarity" value={c.pps.outputPolarity} values={[{ value: 'positive', label: 'Positive' }, { value: 'negative', label: 'Negative' }]} onChange={(outputPolarity) => patch('pps', { outputPolarity })} />
      <ToggleField label="Allow output in holdover" caption="Continue modeled pulses only during the configured holdover window." value={c.pps.allowHoldover} onValueChange={(allowHoldover) => patch('pps', { allowHoldover })} />
    </Panel>
    <Panel title="PPS input" detail="Electrical levels, connector routing and input capture support must be verified for each board.">
      <ToggleField label="Enable input capture" caption="Select PPS as the local reference under GNSS to exercise it in simulation." value={c.pps.inputEnabled} onValueChange={(inputEnabled) => patch('pps', { inputEnabled })} />
      <Choices label="Capture edge" value={c.pps.inputEdge} values={[{ value: 'rising', label: 'Rising' }, { value: 'falling', label: 'Falling' }]} onChange={(inputEdge) => patch('pps', { inputEdge })} />
      <Numeric label="Input cable compensation (ns)" value={c.pps.inputCableDelayNs} onChange={(inputCableDelayNs) => patch('pps', { inputCableDelayNs })} />
      <Text style={s.body}>Pin-level phase, polarity, cable compensation and pulse shapes are saved in the profile. The simulator models output gating only.</Text>
    </Panel>
  </>;
  if (section === 'gnss') return <>
    <Panel title="Reference source">
      <Choices label="Grandmaster reference" value={c.gnss.reference} values={[{ value: 'gnss', label: 'GNSS + PPS' }, { value: 'pps', label: 'External PPS' }, { value: 'free-running', label: 'Free running' }]} onChange={(reference) => patch('gnss', { reference })} />
      <Text style={s.body}>PPS alone provides a second boundary, without a date or UTC offset. No UTC traceability is inferred from an input pulse. Free running is never reported as locked.</Text>
    </Panel>
    <Panel title="GNSS interface" detail="Receiver settings are saved as a draft. No GNSS receiver or serial bridge has been identified on the attached hardware.">
      <ToggleField label="Enable GNSS reference" caption="In simulation this makes the modeled GNSS reference available." value={c.gnss.enabled} onValueChange={(enabled) => patch('gnss', { enabled })} />
      <Choices label="Receiver protocol" value={c.gnss.protocol} values={[{ value: 'NMEA', label: 'NMEA' }, { value: 'UBX', label: 'UBX' }]} onChange={(protocol) => patch('gnss', { protocol })} />
      <Choices label="Serial baud rate" value={String(c.gnss.baud)} values={[9600, 19200, 38400, 57600, 115200].map((v) => ({ value: String(v), label: String(v) }))} onChange={(v) => patch('gnss', { baud: Number(v) })} />
      {(['GPS', 'Galileo', 'GLONASS', 'BeiDou'] as const).map((name) => <ToggleField key={name} label={name} caption="Requested constellation, subject to receiver support." value={c.gnss.constellations.includes(name)} onValueChange={(enabled) => patch('gnss', { constellations: enabled ? [...c.gnss.constellations, name] : c.gnss.constellations.filter((v) => v !== name) })} />)}
    </Panel>
    <Panel title="Receiver telemetry"><Text style={s.body}>Fix, satellites, antenna status, time accuracy and time-of-day messages will appear here when a receiver transport is implemented. No receiver measurements are available.</Text></Panel>
  </>;
  if (section === 'ptp') return <>
    <Panel title="PTP role" detail="These are configuration drafts. The simulator disciplines a modeled clock; it does not send PTP packets or implement BMCA.">
      <Choices label="Clock role" value={c.ptp.role} values={[{ value: 'follower', label: 'Follower' }, { value: 'grandmaster', label: 'Grandmaster' }, { value: 'auto', label: 'Automatic' }]} onChange={(role) => patch('ptp', { role })} />
      <Text style={s.body}>Follower uses a simulated remote reference. Grandmaster uses the local GNSS/PPS selection. Automatic assumes a remote grandmaster is available; election is not simulated.</Text>
      <Numeric label="Domain number" value={c.ptp.domain} onChange={(domain) => patch('ptp', { domain })} hint="0 to 127. A matching domain alone does not establish profile compatibility." />
      <Choices label="Transport" value={c.ptp.transport} values={(['UDPv4', 'UDPv6', 'L2'] as const).map((value) => ({ value, label: value }))} onChange={(transport) => patch('ptp', { transport })} />
      <Choices label="Delay mechanism" value={c.ptp.delayMechanism} values={[{ value: 'E2E', label: 'End to end' }, { value: 'P2P', label: 'Peer delay' }]} onChange={(delayMechanism) => patch('ptp', { delayMechanism })} />
      <ToggleField label="Two-step clock" caption="Requested timestamp mode. Actual support must be negotiated with the device." value={c.ptp.twoStep} onValueChange={(twoStep) => patch('ptp', { twoStep })} />
    </Panel>
    <Panel title="Intervals and election">
      <Numeric label="Log₂ Sync interval" value={c.ptp.logSyncInterval} onChange={(logSyncInterval) => patch('ptp', { logSyncInterval })} hint={`Simulation sample spacing: ${Number.isFinite(c.ptp.logSyncInterval) ? 2 ** c.ptp.logSyncInterval : '?'} seconds.`} />
      <Numeric label="Log₂ Announce interval" value={c.ptp.logAnnounceInterval} onChange={(logAnnounceInterval) => patch('ptp', { logAnnounceInterval })} />
      <Numeric label="Announce receipt timeout" value={c.ptp.announceReceiptTimeout} onChange={(announceReceiptTimeout) => patch('ptp', { announceReceiptTimeout })} />
      <Numeric label="Priority 1" value={c.ptp.priority1} onChange={(priority1) => patch('ptp', { priority1 })} />
      <Numeric label="Priority 2" value={c.ptp.priority2} onChange={(priority2) => patch('ptp', { priority2 })} />
      <Numeric label="Delay asymmetry correction (ns)" value={c.ptp.delayAsymmetryNs} onChange={(delayAsymmetryNs) => patch('ptp', { delayAsymmetryNs })} />
      <Text style={s.body}>Transport, delay mechanism, priorities, announce settings and asymmetry are saved for future packet-engine integration. The simulator uses the role and Sync interval.</Text>
    </Panel>
  </>;
  return <>
    <Panel title="Servo algorithm" detail="Experimental controllers implemented in the app for synthetic measurements. They are not a port of ptp4l.">
      <Choices label="Servo" value={c.servo.kind} values={[{ value: 'pi', label: 'PI' }, { value: 'linreg', label: 'LinReg' }, { value: 'kalman', label: 'Kalman' }, { value: 'adaptive', label: 'Adaptive PI' }]} onChange={(kind) => patch('servo', { kind })} />
      <Text style={s.body}>{({ pi: 'Proportional-integral control with bounded output and anti-windup.', linreg: 'Windowed regression estimates oscillator drift after removing applied corrections.', kalman: 'Two-state phase and frequency estimator with configurable measurement and process noise.', adaptive: 'PI gains decrease as measured phase changes become noisier.' })[c.servo.kind]}</Text>
      <Numeric label="Proportional gain (1/s)" value={c.servo.kp} onChange={(kp) => patch('servo', { kp })} />
      {['pi', 'adaptive'].includes(c.servo.kind) ? <Numeric label="Integral gain (1/s²)" value={c.servo.ki} onChange={(ki) => patch('servo', { ki })} /> : null}
      {c.servo.kind === 'linreg' ? <Numeric label="Regression window (samples)" value={c.servo.window} onChange={(window) => patch('servo', { window })} /> : null}
      {['kalman', 'adaptive'].includes(c.servo.kind) ? <Numeric label="Measurement noise (ns RMS)" value={c.servo.measurementNoiseNs} onChange={(measurementNoiseNs) => patch('servo', { measurementNoiseNs })} /> : null}
      {c.servo.kind === 'kalman' ? <Numeric label="Process noise (ppb/√s)" value={c.servo.processNoisePpb} onChange={(processNoisePpb) => patch('servo', { processNoisePpb })} /> : null}
    </Panel>
    <Panel title="Limits, lock and holdover">
      <Numeric label="Maximum correction (ppb)" value={c.servo.maxPpb} onChange={(maxPpb) => patch('servo', { maxPpb })} />
      <Numeric label="Lock threshold (ns)" value={c.servo.lockThresholdNs} onChange={(lockThresholdNs) => patch('servo', { lockThresholdNs })} />
      <Numeric label="Consecutive samples for lock" value={c.servo.lockSamples} onChange={(lockSamples) => patch('servo', { lockSamples })} />
      <Numeric label="Absolute offset rejection limit (ns)" value={c.servo.outlierNs} onChange={(outlierNs) => patch('servo', { outlierNs })} />
      <Numeric label="Holdover limit (seconds)" value={c.servo.holdoverSeconds} onChange={(holdoverSeconds) => patch('servo', { holdoverSeconds })} />
      <Text style={s.body}>Positive offset means the local clock is ahead. Positive frequency correction speeds up the clock. A missing reference clears lock immediately; expired holdover becomes unlocked.</Text>
    </Panel>
    <Panel title="Simulation conditions">
      <View style={s.message}><Text style={s.body}>Changes apply when starting the next simulation. One modeled sample advances every 250 ms of screen time.</Text></View>
      <Numeric label="Initial phase offset (ns)" value={c.simulation.initialOffsetNs} onChange={(initialOffsetNs) => patch('simulation', { initialOffsetNs })} />
      <Numeric label="Free oscillator error (ppb)" value={c.simulation.oscillatorPpb} onChange={(oscillatorPpb) => patch('simulation', { oscillatorPpb })} />
      <Numeric label="Mean path delay (ns)" value={c.simulation.pathDelayNs} onChange={(pathDelayNs) => patch('simulation', { pathDelayNs })} />
      <Numeric label="Measurement jitter (ns RMS)" value={c.simulation.jitterNs} onChange={(jitterNs) => patch('simulation', { jitterNs })} />
      <Numeric label="Repeatable random seed" value={c.simulation.seed} onChange={(seed) => patch('simulation', { seed })} />
    </Panel>
  </>;
}
