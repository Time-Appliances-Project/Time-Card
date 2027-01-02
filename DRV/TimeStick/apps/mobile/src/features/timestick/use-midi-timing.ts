import { validateAppServo, type AppServoConfig } from "../../../../../packages/timestick-client/app-servo";
import { useCallback, useEffect, useRef, useState } from 'react';
import { useFocusEffect } from 'expo-router';
import { AppState } from 'react-native';
import { nativeTimeStick, type MIDITimingStatus, type NCMTimingOptions, type MIDIRoleSelection } from './native';
import { readTimingControls } from './timing-controls';
import { midiSession } from './midi-session';
import { prepareTimingConnection } from './auto-connect';
import { ethernetFirstTransport, switchEthernetFirstTiming, type EthernetFirstTarget } from './ethernet-first';
import { timeStickErrorMessage } from './errors';
import type { GNSSCommand } from './gnss';
import type { NetworkSnapshot } from './model';
import { ncmInterfaces, validateNCMOptions, type TimingConnection } from './ncm-connection';

export function useMIDITiming() {
  const [transport, setTransport] = useState<TimingConnection>('midi');
  const [network, setNetwork] = useState<NetworkSnapshot | null>(null);
  const [ncmOptions, setNCMOptions] = useState<NCMTimingOptions>({ interfaceName: '', localIPv4: '', deviceMAC: '' });
  const [sources, setSources] = useState<{ id: number; name: string }[]>([]);
  const [ethernetFirstTargets, setEthernetFirstTargets] = useState<EthernetFirstTarget[]>([]);
  const [status, setStatus] = useState<MIDITimingStatus | null>(null);
  const [message, setMessage] = useState('Connect Time Stick with MIDI timing firmware to begin.');
  const [busy, setBusy] = useState(false), [connectionBusy, setConnectionBusy] = useState(false);
  const [selectedRateHz, setSelectedRateHz] = useState('1');
  const [selectedDomain, setSelectedDomain] = useState(42);
  useEffect(() => { setSelectedDomain(status?.control?.domain ?? 42); }, [status?.sessionID, status?.control?.domain]);
  const [error, setError] = useState<string | null>(null);
  const focused = useRef(false), busyRef = useRef(false), epoch = useRef(0), connectionIntent = useRef(0);
  const switchingFromEthernet = useRef(false);
  const automaticLoader = useRef<{ load: () => Promise<void>; cancel: () => void } | null>(null);
  const registerAutomaticLoader = useCallback((loader: { load: () => Promise<void>; cancel: () => void }) => {
    automaticLoader.current = loader;
    return () => { if (automaticLoader.current === loader) automaticLoader.current = null; };
  }, []);
  const available = transport === 'midi' ? !!(nativeTimeStick?.midiSources && nativeTimeStick.midiConnect && nativeTimeStick.midiCommand)
    : !!(nativeTimeStick?.ncmConnect && nativeTimeStick.ncmCommand && nativeTimeStick.ncmStatus);
  const readStatus = () => (transport === 'ncm' ? nativeTimeStick?.ncmStatus?.() : nativeTimeStick?.midiStatus?.()) ?? Promise.resolve(null);
  const disconnectTransport = () => transport === 'ncm' ? nativeTimeStick?.ncmDisconnect?.() : nativeTimeStick?.midiDisconnect?.();
  useFocusEffect(useCallback(() => {
    focused.current = true; setBusy(busyRef.current); let polling = false;
    const poll = async () => {
      if (polling || switchingFromEthernet.current || AppState.currentState !== 'active') return;
      polling = true; const token = epoch.current;
      try { const value = await (transport === 'ncm' ? nativeTimeStick?.ncmStatus?.() : nativeTimeStick?.midiStatus?.());
        if (focused.current && token === epoch.current) setStatus(value ?? null); }
      catch { if (focused.current && token === epoch.current) setMessage('Timing monitoring is unavailable.'); }
      finally { polling = false; }
    };
    void poll(); const timer = setInterval(poll, 500);
    // Native lifecycle owns Stop and disconnect on background. Do not race it from JS.
    const subscription = AppState.addEventListener('change', state => {
      if (state === 'background') epoch.current++;
      if (state === 'active') void poll();
    });
    return () => {
      focused.current = false; epoch.current++; connectionIntent.current++; clearInterval(timer); subscription.remove();
      const close = transport === 'ncm' ? nativeTimeStick?.ncmDisconnect?.() : nativeTimeStick?.midiDisconnect?.();
      void close?.catch(() => undefined);
    };
  }, [transport]));
  const action = async (task: () => Promise<void>, onError?: (message: string) => void) => {
    if (busyRef.current) return;
    busyRef.current = true; setBusy(true); setError(null);
    try { await task(); }
    catch (error) {
      if (focused.current) {
        const text = timeStickErrorMessage(error);
        setMessage(text); setError(text); onError?.(text);
      }
    }
    finally { busyRef.current = false; if (focused.current) setBusy(false); }
  };
  const connectTo = async (id: number, mayLoad = true): Promise<void> => {
    if (transport !== 'midi' || !available) throw new Error('USB MIDI timing is unavailable for this selection.');
    if (!focused.current || AppState.currentState !== 'active') return;
    const intent = connectionIntent.current;
    setMessage('Connecting and checking Time Stick controls…');
    await nativeTimeStick!.midiConnect!(id);
    // USB permission can pause Android's activity. Continue only the same explicit connection
    // after native code has waited for the foreground; cancellation/navigation still wins.
    if (!focused.current || intent !== connectionIntent.current || AppState.currentState !== 'active') {
      await nativeTimeStick!.midiDisconnect!(); return;
    }
    const token = epoch.current;
    for (let n = 0; n < 40; n++) {
      if (!focused.current || token !== epoch.current) return;
      const value = await nativeTimeStick!.midiStatus!();
      if (!focused.current || token !== epoch.current) return;
      setStatus(value);
      if (value.receiving) {
        if (!value.commandPortAvailable) throw new Error('Telemetry is connected, but this USB profile has no control output. Reconnect Time Stick. If it persists, its firmware or cached USB profile needs service.');
        const identified = await readTimingControls(nativeTimeStick!);
        if (!focused.current || token !== epoch.current) return;
        setStatus(identified); setSources([]);
        setMessage(identified.control?.profile === 'HardwareGM' ? 'Hardware grandmaster connected. Start it, then start the connected follower.' : 'Time Stick connected. With a Time Stick reference, tap Start on the grandmaster and then on this follower.'); return;
      }
      await new Promise(resolve => setTimeout(resolve, 200));
    }
    if (mayLoad && automaticLoader.current && focused.current && token === epoch.current && AppState.currentState === 'active') {
      await nativeTimeStick!.midiDisconnect!();
      await loadAndConnect(); return;
    }
    throw new Error('No Time Stick telemetry received. Check the USB connection and timing firmware, then reconnect.');
  };
  const loadAndConnect = async () => {
    const loader = automaticLoader.current, token = epoch.current;
    if (!loader || !focused.current || AppState.currentState !== 'active') throw new Error('Open Device to prepare Time Stick.');
    setMessage('Preparing Time Stick automatically. Keep it connected and Time Card Studio open.');
    await prepareTimingConnection({ load: loader.load, sources: nativeTimeStick!.midiSources!,
      cancelled: () => !focused.current || token !== epoch.current || AppState.currentState !== 'active',
      connect: id => connectTo(id, false) });
  };
  const refreshInterfaces = async () => {
    if (!nativeTimeStick || !focused.current || AppState.currentState !== 'active') return;
    const token = epoch.current, value = await nativeTimeStick.snapshot();
    if (!focused.current || token !== epoch.current) return;
    setNetwork(value);
    setMessage(ncmInterfaces(value).length ? 'Select the wired interface, its address and the physical device MAC, then Identify.' : 'No active wired link-local IPv4 interface found. Check Time Stick and refresh interfaces.');
  };
  const bootTransport = ethernetFirstTransport(nativeTimeStick);
  const switchTiming = async (target?: EthernetFirstTarget) => {
    if (!bootTransport?.ethernetFirstTargets || transport !== 'midi' || status?.connected) return;
    const intent = connectionIntent.current;
    let token = epoch.current;
    const active = () => focused.current && token === epoch.current && intent === connectionIntent.current && AppState.currentState === 'active';
    if (!active()) return;
    setConnectionBusy(true);
    try {
      setMessage('Finding Ethernet-first Time Sticks…');
      const found = await bootTransport.ethernetFirstTargets();
      if (!active()) return;
      setEthernetFirstTargets(found);
      const selected = target ? found.find(device => device.serial === target.serial && device.deviceMAC === target.deviceMAC &&
        device.interfaceName === target.interfaceName && device.localIPv4 === target.localIPv4) : found.length === 1 ? found[0] : undefined;
      if (!selected) {
        if (target || !found.length) throw new Error('No matching Ethernet-first Time Stick is reachable on USB Ethernet. Check the cable and the adapter’s link-local IPv4 address.');
        return;
      }
      // The selector disappears before the application opens its own MIDI port.
      // Retire pending status reads and let the handoff own discovery until then.
      token = ++epoch.current;
      switchingFromEthernet.current = true;
      setStatus(null);
      setMessage('Switching to Timing mode…');
      const id = await switchEthernetFirstTiming({ transport: bootTransport, target: selected, active });
      if (active()) { setEthernetFirstTargets([]); await connectTo(id, false); }
    } finally {
      switchingFromEthernet.current = false;
      setConnectionBusy(false);
    }
  };
  const session = midiSession(status);
  const currentMeasurement = status?.exchanges?.at(-1);
  const measuredThisRun = currentMeasurement?.generation === status?.control?.generation &&
    Number.isFinite(status?.lastMeasurementAgeSeconds) && status!.lastMeasurementAgeSeconds! < 2;
  const displayMessage = session.recoveryMessage || error || status?.appServo?.error || status?.shutdownError || status?.renewalError || (connectionBusy ? message : null) || status?.interruptionReason || session.stoppedMessage || (status?.electedRole && status.receiving ? session.label : null) || (session.active && measuredThisRun
    ? 'Receiving hardware timestamp exchanges and acknowledged clock corrections.'
    : session.active && session.grandmaster
      ? 'The Time Stick hardware grandmaster is running. Inspect its independent T1/T4 timestamps and message counters.'
      : session.active && status?.control?.phase === 2
        ? 'Waiting for timestamped exchanges from the PTP reference.' : !status?.connected && !busy ? 'Connect Time Stick to begin.' : message);
  return { sources, status, message: displayMessage, error, busy, available, action, transport, ncmOptions, registerAutomaticLoader, connectionBusy,
    ethernetFirstAvailable: transport === 'midi' && !!bootTransport?.ethernetFirstTargets,
    ethernetFirstTargets,
    switchEthernetFirst: (target?: EthernetFirstTarget) => action(() => switchTiming(target)),
    refreshFirmwareControls: async () => {
      if (transport !== 'midi' || !nativeTimeStick || !focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current, value = await readTimingControls(nativeTimeStick);
      if (focused.current && token === epoch.current) { setStatus(value); setMessage('Updated firmware controls checked.'); }
    },
    cancelConnection: () => { epoch.current++; connectionIntent.current++; automaticLoader.current?.cancel(); void nativeTimeStick?.midiDisconnect?.(); setMessage('Connection cancelled.'); },
    configureServo: (config: AppServoConfig) => action(async () => {
      if (transport !== 'midi' || !nativeTimeStick?.midiConfigureServo) throw new Error('App servo controls are unavailable in this transport.');
      if (!focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current, value = await nativeTimeStick.midiConfigureServo(validateAppServo(config));
      if (!focused.current || token !== epoch.current) return;
      setStatus(value); setMessage('Servo settings saved for the next follower run.');
    }),
    selectedDomain, domainValid: Number.isInteger(selectedDomain) && selectedDomain >= 0 && selectedDomain <= 255,
    domainSelectionAvailable: transport === 'midi' && !!nativeTimeStick?.midiDomain,
    selectDomain: (value: number) => { if (!busyRef.current && !session.unsettled) setSelectedDomain(value); },
    applyDomain: () => action(async () => {
      if (!nativeTimeStick?.midiDomain || transport !== 'midi') throw new Error('Domain selection is unavailable for this connection.');
      const token = epoch.current;
      const value = await nativeTimeStick.midiDomain(selectedDomain);
      if (!focused.current || token !== epoch.current) return;
      setStatus(value); setMessage(`PTP domain ${value.control?.domain} confirmed by Time Stick.`);
    }),
    selectedRateHz, rateSelectionAvailable: transport === 'midi' && !!nativeTimeStick?.midiRate,
    selectRate: (hz: string) => { if (!busyRef.current && !session.unsettled && ['1', '2', '4'].includes(hz)) setSelectedRateHz(hz); },
    roleSelectionAvailable: transport === 'midi' && !!nativeTimeStick?.midiSelectRole,
    selectRole: (role: MIDIRoleSelection) => action(async () => {
      if (transport !== 'midi' || !nativeTimeStick?.midiSelectRole) throw new Error('Role selection is unavailable in this app transport.');
      if (!focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current, value = await nativeTimeStick.midiSelectRole(role);
      if (!focused.current || token !== epoch.current) return;
      setStatus(value); setMessage(`${role === 'grandmaster' ? 'Grandmaster' : 'Follower'} selected for the next run. Tap Start to apply it on Time Stick.`);
    }),
    interfaces: ncmInterfaces(network),
    setNCMOptions: (value: NCMTimingOptions) => { if (!busyRef.current && !status?.connected) setNCMOptions(value); },
    refreshInterfaces: () => action(refreshInterfaces),
    selectTransport: (next: TimingConnection) => action(async () => {
      if (next === transport || !focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current;
      await disconnectTransport();
      if (!focused.current || token !== epoch.current) return;
      const old = await readStatus();
      if (old?.mayOwnActiveRun || old?.gnss?.mayOwnRX || old?.shutdownError) throw new Error('The previous session did not confirm Stop. Resolve its cleanup before changing connections.');
      epoch.current++; setStatus(null); setSources([]); setTransport(next);
      setMessage(next === 'ncm' ? 'Refresh interfaces, select the wired connection and Identify Time Stick. Stock Ethernet firmware does not provide this timing service.' : 'Connect Time Stick with USB MIDI timing firmware to begin.');
    }),
    gnssCommand: (options: GNSSCommand, onError?: (message: string) => void) => action(async () => {
      if (transport !== 'midi') throw new Error('GNSS receive is not provided by the Ethernet timing protocol.');
      if (!nativeTimeStick?.midiGNSSCommand) throw new Error('GNSS receive controls are unavailable in this build.');
      if (!focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current, reply = await nativeTimeStick.midiGNSSCommand(options);
      const value = await readStatus();
      if (!focused.current || token !== epoch.current) return;
      setStatus(value);
      setMessage(reply.availability === 'unsupported' ? 'This firmware does not advertise GNSS receive.' :
        options.operation === 'start' ? 'GNSS receive started. Waiting for serial data.' :
        options.operation === 'stop' ? 'GNSS and PPS stopped.' :
        options.operation === 'startTX' ? 'GNSS serial transmit configured. No bytes sent yet.' :
        options.operation === 'write' ? `${reply.lastTXAccepted ?? 0} bytes accepted by the serial FIFO. This does not confirm receiver delivery.` :
        options.operation === 'pps' ? 'PPS configuration acknowledged.' : options.operation === 'ptm' ? 'PTM snapshot refreshed.' : 'GNSS capabilities checked.');
    }, onError),
    command: (operation: 1 | 2 | 3) => action(async () => {
      const command = transport === 'ncm' ? nativeTimeStick?.ncmCommand : nativeTimeStick?.midiCommand;
      if (!command) throw new Error('Timing controls are unavailable in this build.');
      if (!focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current;
      if (operation === 2 && transport === 'midi' && status?.domainSupported) {
        if (!nativeTimeStick?.midiDomain) throw new Error('Update Time Card Studio to configure the hardware PTP domain.');
        const configured = await nativeTimeStick.midiDomain(selectedDomain);
        if (!focused.current || token !== epoch.current) return;
        setStatus(configured);
        if (configured.control?.domain !== selectedDomain) throw new Error('The device did not confirm the selected domain. Start was not sent.');
      }
      if (operation === 2 && transport === 'midi' && status?.exchangeRateSupported) {
        if (!nativeTimeStick?.midiRate) throw new Error('Update Time Card Studio to configure this firmware rate.');
        const configured = await nativeTimeStick.midiRate(Number(selectedRateHz));
        if (!focused.current || token !== epoch.current) return;
        setStatus(configured);
        if (configured.exchangeRateHz !== Number(selectedRateHz)) throw new Error('The device did not confirm the selected PTP rate. Start was not sent.');
      }
      const reply = transport === 'ncm' ? await nativeTimeStick!.ncmCommand!(operation) : operation === 1 ? null : await nativeTimeStick!.midiCommand!(operation);
      const value = transport === 'midi' && operation === 1 ? await readTimingControls(nativeTimeStick!) : await readStatus();
      if (!focused.current || token !== epoch.current) return;
      setStatus(value);
      setMessage(operation === 1 ? 'Device controls checked.' : operation === 2 ?
        value?.control?.profile === 'HardwareGM' ? 'Grandmaster Start acknowledged. Waiting for the Ethernet link and hardware timestamps.' : 'Start acknowledged. Waiting for the Ethernet link and PTP reference.' :
        reply?.nominalAndBuffersRestored ? 'PTP stopped. The device confirmed clock correction and packet buffers restored.' :
        'Stop replied, but hardware cleanup was not confirmed.');
    }),
    scan: () => action(async () => {
      setConnectionBusy(true);
      try {
      if (!available) throw new Error('Direct timing requires an installed Time Card Studio app with USB timing support.');
      if (!focused.current || AppState.currentState !== 'active') return;
      const token = epoch.current;
      if (transport === 'ncm') {
        // Refresh just before connecting; stale interface selections never silently pick another NIC.
        const latest = await nativeTimeStick!.snapshot();
        if (!focused.current || token !== epoch.current) return;
        setNetwork(latest);
        const value = await nativeTimeStick!.ncmConnect!(validateNCMOptions(ncmOptions, latest));
        if (!focused.current || token !== epoch.current) return;
        setStatus(value); setMessage('Ethernet timing identified. Start when the PTP reference is ready.'); return;
      }
      const found = (await nativeTimeStick!.midiSources!()).filter(source => /^(AX88279A|Time\s*Stick)(?:\b|$)/i.test(source.name));
      if (!focused.current || token !== epoch.current) return;
      setSources(found);
      if (found.length === 1) await connectTo(found[0].id);
      else if (!found.length && automaticLoader.current) await loadAndConnect();
      else setMessage(found.length ? 'Select the Time Stick to connect.' : 'No USB timing device found. Connect Time Stick and try again.');
      } finally { setConnectionBusy(false); }
    }),
    connect: (id: number) => action(async () => { setConnectionBusy(true); try { await connectTo(id); } finally { setConnectionBusy(false); } }),
    exportRun: async () => {
      const exportRun = transport === 'ncm' ? nativeTimeStick?.ncmExportRun : nativeTimeStick?.midiExportRun;
      if (!exportRun) throw new Error('No timing report is available.');
      return transport === 'ncm' ? nativeTimeStick!.ncmExportRun!() : nativeTimeStick!.midiExportRun!();
    },
    disconnect: () => action(async () => {
      const token = epoch.current;
      await disconnectTransport();
      const value = await readStatus();
      if (!focused.current || token !== epoch.current) return;
      setStatus(value); setSources([]);
      setMessage(value?.shutdownError ?? 'Disconnected. Measurements are saved on this device.');
    }),
  };
}
export type MIDITimingController = ReturnType<typeof useMIDITiming>;
