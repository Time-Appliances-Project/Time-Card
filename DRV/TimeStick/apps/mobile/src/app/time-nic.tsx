import { useEffect, useRef, useState } from 'react';
import { View } from 'react-native';
import { Stack } from 'expo-router';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { Screen } from '@/components/ui';
import { isDesktop } from '@/utils/desktop';
import { appServoConfigKey, appServoNames, defaultAppServo, type AppServoConfig } from '../../../../packages/timestick-client/app-servo';
import { AppServoEngine } from '../../../../packages/timestick-client/servo-engine';
import type { TelemetrySample } from '../../../../packages/timing-lab/telemetry';
import { ServoSettings } from '@/features/timestick/app-servo-panel';
import { Choices, Disclosure, Numeric, Panel, labStyles as s } from '@/features/timestick/components';
import { exportTimeStickFile } from '@/features/timestick/export';
import { TelemetryDashboard } from '@/features/timestick/telemetry-dashboard';
import { nicCall, type NICAdapter, type NICEvent, type NICRole, type NICStatus } from '@/features/timestick/time-nic';

const DEFAULT_STEP = 20_000;
const configKey = 'timenic.servo';
type PPSMode = 'off' | 'input' | 'output';
type Run = { session: string; adapter: NICAdapter; domain: number; transport: string; role: NICRole; config: AppServoConfig };

function loadServo() {
  try {
    const stored = typeof window === 'undefined' ? null : window.localStorage.getItem(configKey);
    return stored ? new AppServoEngine(JSON.parse(stored)).config : defaultAppServo;
  } catch { return defaultAppServo; }
}

export default function TimeNICScreen() {
  return <Screen>
    <Stack.Screen options={{ title: 'TimeNIC' }} />
    {isDesktop() ? <TimeNIC /> : <Panel title="TimeNIC"><Text>Available in Time Card Studio for Linux and Windows.</Text></Panel>}
  </Screen>;
}

function TimeNIC() {
  const linux = !navigator.platform.startsWith('Win');
  const [adapters, setAdapters] = useState<NICAdapter[]>([]);
  const [adapterId, setAdapterId] = useState('');
  const [role, setRole] = useState<NICRole>('follower');
  const [transport, setTransport] = useState('udp4');
  const [domain, setDomain] = useState(0);
  const [taiOffset, setTaiOffset] = useState(37);
  const [stepThresholdNs, setStepThreshold] = useState(DEFAULT_STEP);
  const [config, setConfig] = useState(loadServo);
  const [status, setStatus] = useState<NICStatus>({ active: false });
  const [grandmaster, setGrandmaster] = useState<{ syncSent?: number; delayResponses?: number }>({});
  const [recording, setRecording] = useState<Run | null>(null);
  const [samples, setSamples] = useState<TelemetrySample[]>([]);
  const [firstLock, setFirstLock] = useState<number>();
  const [latestPPS, setLatestPPS] = useState<NICEvent>();
  const [ppsCount, setPPSCount] = useState(0);
  const [ppsMode, setPPSMode] = useState<PPSMode>('off');
  const [pin, setPin] = useState(0);
  const [channel, setChannel] = useState(0);
  const [width, setWidth] = useState(0);
  const [edge, setEdge] = useState('rising');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const current = useRef<Run | null>(null);
  const mounted = useRef(false);
  const selected = adapters.find(adapter => adapter.id === adapterId);

  function refresh() {
    return nicCall<NICAdapter[]>('Adapters').then(value => {
      if (!mounted.current) return;
      setAdapters(value);
      setAdapterId(old => value.some(adapter => adapter.id === old) ? old : (value.find(adapter => adapter.up && adapter.canRun) ?? value[0])?.id ?? '');
    });
  }

  async function action(operation: () => Promise<void>) {
    setBusy(true);
    setMessage('');
    try { await operation(); }
    catch (error) { if (mounted.current) setMessage(String(error)); }
    finally { if (mounted.current) setBusy(false); }
  }

  useEffect(() => {
    mounted.current = true;
    void action(refresh);
    return () => {
      mounted.current = false;
      const run = current.current;
      current.current = null;
      if (run) void nicCall('Stop', { session: run.session }).catch(() => {});
    };
  }, []);

  useEffect(() => {
    if (!recording || !status.active) return;
    const run = recording;
    let timer: ReturnType<typeof setTimeout>;
    let disposed = false;
    let servo = new AppServoEngine(run.config);
    let generation: number | undefined, lastId = 0, origin: number | undefined, lockReported = false;

    async function poll() {
      try {
        const observed = await nicCall<NICStatus>('Status', { session: run.session });
        if (disposed || current.current !== run) return;
        setStatus(observed);
        if (!observed.active) {
          current.current = null;
          if (observed.error) setMessage(observed.error);
          return;
        }
        if (observed.role === 'grandmaster') setGrandmaster({ syncSent: observed.syncSent, delayResponses: observed.delayResponses });
        if (observed.ppsEvents?.length) {
          setLatestPPS(observed.ppsEvents.at(-1));
          setPPSCount(total => total + observed.ppsEvents!.length);
        }
        if (observed.generation !== generation) {
          generation = observed.generation;
          servo = new AppServoEngine(run.config);
          lockReported = false;
          setFirstLock(undefined);
        }
        const sample = observed.role === 'follower' ? observed.sample : undefined;
        if (sample && sample.id > lastId) {
          lastId = sample.id;
          origin ??= sample.seconds;
          const seconds = sample.seconds - origin;
          const pending = servo.fork();
          const proposed = pending.propose(seconds, sample.offsetNs, 1, 20);
          const correction = await nicCall<{ ppb: number; effectivePpb: number }>('Correct', {
            session: run.session, id: sample.id, ppb: proposed,
          }).catch(error => {
            if (String(error).includes('measurement expired before correction')) return null;
            throw error;
          });
          if (disposed || current.current !== run) return;
          if (!correction) {
            timer = setTimeout(() => void poll(), 180);
            return;
          }
          pending.acknowledgeFrequency(correction.ppb, correction.effectivePpb, 0);
          servo = pending;
          const locked = servo.goodSamples >= run.config.lockSamples;
          if (locked && !lockReported) {
            lockReported = true;
            setFirstLock(seconds);
          }
          setSamples(rows => [...rows.slice(-599), {
            seconds, generation, offsetNs: sample.offsetNs, pathDelayNs: sample.pathDelayNs,
            correctionPpb: correction.effectivePpb, accepted: true, state: locked ? 'locked' : 'acquiring',
          }]);
        }
        timer = setTimeout(() => void poll(), 180);
      } catch (error) {
        if (disposed || current.current !== run) return;
        await nicCall('Stop', { session: run.session }).catch(() => {});
        if (disposed || current.current !== run) return;
        current.current = null;
        setStatus({ active: false, error: String(error) });
        setMessage(String(error));
      }
    }

    void poll();
    return () => { disposed = true; clearTimeout(timer); };
  }, [recording, status.active]);

  async function start() {
    if (!selected) return;
    const next = await nicCall<NICStatus>('Start', { adapter: selected.id, role, domain, transport, taiOffset, stepThresholdNs });
    if (!next.active || !next.session) throw new Error(next.error ?? 'The adapter did not start.');
    if (!mounted.current) {
      await nicCall('Stop', { session: next.session });
      return;
    }
    const run = { session: next.session, adapter: selected, domain, transport, role, config };
    current.current = run;
    setSamples([]); setGrandmaster({}); setFirstLock(undefined); setLatestPPS(undefined); setPPSCount(0);
    setPPSMode('off'); setRecording(run); setStatus(next);
  }

  async function stop() {
    const run = current.current;
    if (!run) return;
    await nicCall('Stop', { session: run.session });
    if (current.current === run) current.current = null;
    setStatus({ active: false });
  }

  const locked = busy || status.active;
  const ppsAvailable = !!selected?.pins.length && !!(selected.ppsInputs || selected.ppsOutputs);
  const valid = Number.isInteger(domain) && domain >= 0 && domain <= 255 &&
    Number.isInteger(taiOffset) && taiOffset >= 0 && taiOffset <= 100 &&
    Number.isInteger(stepThresholdNs) && stepThresholdNs >= 0 && stepThresholdNs <= 1_000_000 &&
    config.maxPpb <= (selected?.maxPpb ?? 100_000);

  return <View style={{ gap: 16 }}>
    <Panel title="Network adapter" detail={status.active ? `Running · ${status.role ?? 'waiting'} · Domain ${recording?.domain}` : undefined}>
      <Choices label="Ethernet adapter" value={adapterId} disabled={locked} onChange={id => { setAdapterId(id); setPin(0); setChannel(0); }}
        values={adapters.map(adapter => ({ value: adapter.id, label: `${adapter.label}${adapter.up ? '' : ' · no link'}` }))} />
      <ActionButton label="Refresh adapters" kind="secondary" disabled={locked} onPress={() => void action(refresh)} />
      {selected ? <Text style={s.body}>{selected.timestampSource} · {selected.clock}{selected.reason ? ` · ${selected.reason}` : ''}</Text> : null}
      <Choices label="Role" value={role} disabled={locked} onChange={setRole}
        values={[{ value: 'follower', label: 'Follower' }, { value: 'grandmaster', label: 'Grandmaster' }, { value: 'automatic', label: 'Automatic' }]} />
      {linux ? <Choices label="Transport" value={transport} disabled={locked} onChange={setTransport}
        values={[{ value: 'udp4', label: 'IPv4 multicast' }, { value: 'l2', label: 'Layer 2' }]} /> : null}
      <Numeric label="PTP domain" value={domain} disabled={locked} onChange={setDomain} />
      {role !== 'follower' ? <Numeric label="TAI − UTC (seconds)" value={taiOffset} disabled={locked} onChange={setTaiOffset}
        hint="Used to initialize the grandmaster from the host clock." /> : null}
      {role !== 'grandmaster' ? <Numeric label="Startup step threshold (ns)" value={stepThresholdNs} disabled={locked} onChange={setStepThreshold}
        hint="0 disables stepping. The threshold applies to the first measurement after selecting a grandmaster." /> : null}
      {selected?.maxPpb != null && config.maxPpb > selected.maxPpb ? <Text style={s.body}>Set the servo frequency limit to {selected.maxPpb} ppb or less for this adapter.</Text> : null}
      {message ? <Text accessibilityLiveRegion="polite" style={s.body}>{message}</Text> : null}
      {status.active ? <ActionButton label="Stop PTP" disabled={busy} onPress={() => void action(stop)} /> :
        <ActionButton label="Start PTP" disabled={busy || !selected?.up || !selected.canRun || !valid} onPress={() => void action(start)} />}
    </Panel>
    {role !== 'grandmaster' ? <Disclosure title={`Servo · ${appServoNames[config.kind]}`}>
      <ServoSettings key={appServoConfigKey(config)} config={config} busy={locked} apply={next => {
        setConfig(next);
        if (typeof window !== 'undefined') window.localStorage.setItem(configKey, JSON.stringify(next));
      }} />
    </Disclosure> : null}
    <Panel title="PPS" detail={ppsAvailable ? 'Physical pin routing depends on the adapter board.' : 'PPS pins are unavailable on this adapter through the installed driver.'}>
      {ppsAvailable && selected ? <>
        <Choices label="PPS mode" value={ppsMode} disabled={busy} onChange={mode => { setPPSMode(mode); setChannel(0); }}
          values={[{ value: 'off' as const, label: 'Off' }, ...(selected.ppsInputs ? [{ value: 'input' as const, label: 'Input' }] : []),
            ...(selected.ppsOutputs ? [{ value: 'output' as const, label: 'Output' }] : [])]} />
        {ppsMode !== 'off' ? <>
          <Choices label="Pin" value={String(pin)} disabled={busy} onChange={value => setPin(Number(value))}
            values={selected.pins.map(item => ({ value: String(item.index), label: item.name }))} />
          <Choices label="Channel" value={String(channel)} disabled={busy} onChange={value => setChannel(Number(value))}
            values={Array.from({ length: ppsMode === 'input' ? selected.ppsInputs : selected.ppsOutputs }, (_, value) => ({ value: String(value), label: String(value) }))} />
          {ppsMode === 'input' ? <Choices label="Capture edge" value={edge} disabled={busy} onChange={setEdge}
            values={[{ value: 'rising', label: 'Rising' }, { value: 'falling', label: 'Falling' }, { value: 'both', label: 'Both edges' }]} /> :
            <Numeric label="Pulse width (ns)" value={width} disabled={busy} onChange={setWidth} hint="0 uses the driver default." />}
        </> : null}
        <ActionButton label="Apply PPS" disabled={busy || !status.active || !Number.isInteger(width) || width < 0 || width >= 1_000_000_000}
          onPress={() => void action(async () => {
            const run = current.current;
            if (!run) return;
            await nicCall('PPS', { session: run.session, mode: ppsMode, pin, channel, edge, ...(ppsMode === 'output' && width ? { widthNs: width } : {}) });
          })} />
        <Text style={s.body}>{status.ppsActive ? 'Enabled' : 'Off'}{latestPPS ? ` · ${ppsCount} captured edges · latest ${latestPPS.seconds}.${String(latestPPS.nanoseconds).padStart(9, '0')} s` : ''}</Text>
      </> : null}
    </Panel>
    {(status.role === 'grandmaster' || recording?.role === 'grandmaster') ? <Panel title="Grandmaster dashboard">
      <Text style={s.body}>{grandmaster.syncSent == null ? 'Waiting for transmit counters' : `${grandmaster.syncSent} timestamped Sync messages`}</Text>
      <Text style={s.body}>{grandmaster.delayResponses == null ? 'Waiting for response counters' : `${grandmaster.delayResponses} delay responses`}</Text>
    </Panel> : null}
    {recording && recording.role !== 'grandmaster' && status.role !== 'grandmaster' ? <TelemetryDashboard key={recording.session} samples={samples} source="hardware" running={status.active}
      servoName={appServoNames[recording.config.kind]} reportsLock recordedLockSeconds={firstLock} lockThresholdNs={recording.config.lockThresholdNs} /> : null}
    {recording ? <ActionButton label="Export TimeNIC run" kind="secondary" onPress={() => void action(async () => {
      await exportTimeStickFile(`timenic-${recording.session}.json`, JSON.stringify({ ...recording, firstLock, samples, grandmaster, ppsCount, latestPPS }, null, 2));
    })} /> : null}
  </View>;
}
