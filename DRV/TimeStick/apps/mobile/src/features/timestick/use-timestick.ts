import AsyncStorage from '@react-native-async-storage/async-storage';
import { useFocusEffect } from 'expo-router';
import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState, Platform } from 'react-native';
import { timeStickActivityAllowsWork } from './activity';
import { BridgeInfo, defaultConfig, NetworkSnapshot, parseProfile, TimeStickConfig } from './model';
import { nativeTimeStick } from './native';
import { TimingSample, TimingSimulation } from './simulation';
import { useV3Hardware } from './use-v3-hardware';

const storageKey = 'ispcs.timestick.profiles.v1';
const macCatalyst = Platform.OS === 'ios' && Platform.isMacCatalyst === true;
export interface LabEvent { at: string; message: string }

export function useTimeStick(initialMode: 'hardware' | 'simulation' = 'hardware') {
  const [config, setConfig] = useState(defaultConfig);
  const [profiles, setProfiles] = useState<TimeStickConfig[]>([]);
  const [loading, setLoading] = useState(true);
  const [mode, setMode] = useState<'hardware' | 'simulation'>(initialMode);
  const [snapshot, setSnapshot] = useState<NetworkSnapshot | null>(null);
  const snapshots = useRef<NetworkSnapshot[]>([]);
  const [baseline, setBaseline] = useState<string[] | null>(null);
  const [info, setInfo] = useState<BridgeInfo | null>(null);
  const [clock, setClock] = useState<string | null>(null);
  const [running, setRunning] = useState(false);
  const [runId, setRunId] = useState(0);
  const [samples, setSamples] = useState<TimingSample[]>([]);
  const [firstLockSeconds, setFirstLockSeconds] = useState<number>();
  const [events, setEvents] = useState<LabEvent[]>([]);
  const [message, setMessage] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(false);
  const simulator = useRef<TimingSimulation | null>(null);
  const [activeConfig, setActiveConfig] = useState<TimeStickConfig | null>(null);
  const mounted = useRef(true), epoch = useRef(0), focused = useRef(false);
  const lastState = useRef('');

  const log = useCallback((message: string) => {
    setEvents((events) => [...events, { at: new Date().toISOString(), message }].slice(-100));
  }, []);

  const hardware = useV3Hardware(snapshot, mode === 'hardware', log);

  const stop = useCallback((reason = 'Simulation stopped.') => {
    if (simulator.current) log(reason);
    simulator.current = null; setRunning(false);
  }, [log]);

  useEffect(() => {
    mounted.current = true;
    void AsyncStorage.getItem(storageKey).then((text) => {
      if (!text || !mounted.current) return;
      const saved: unknown = JSON.parse(text);
      if (!Array.isArray(saved) || saved.length > 20) throw new Error('Invalid saved profiles.');
      const current = saved.filter((p) => p?.model !== 'timestick-1' && p?.model !== 'timestick-2');
      const parsed = current.map((p) => parseProfile(JSON.stringify(p)));
      setProfiles(parsed);
      if (parsed[0]) setConfig(parsed[0]);
    }).catch(() => { if (mounted.current) setMessage('Saved profiles could not be loaded. Defaults are shown.'); })
      .finally(() => { if (mounted.current) setLoading(false); });
    return () => { mounted.current = false; };
  }, []);

  const refresh = useCallback(async () => {
    if (!nativeTimeStick?.isConnected || !focused.current || !timeStickActivityAllowsWork(AppState.currentState, macCatalyst)) return;
    const token = epoch.current;
    try {
      const value = await nativeTimeStick.snapshot();
      if (!mounted.current || !focused.current || token !== epoch.current) return;
      setSnapshot(value); snapshots.current = [...snapshots.current, value].slice(-100);
      if (!busyRef.current) {
        const connected = await nativeTimeStick.isConnected();
        if (!connected && token === epoch.current && !busyRef.current && mounted.current) { setInfo(null); setClock(null); }
      }
    } catch { if (mounted.current) setMessage('Could not read native interface diagnostics.'); }
  }, []);

  useFocusEffect(useCallback(() => {
    focused.current = true;
    void refresh();
    const timer = setInterval(() => void refresh(), 3000);
    const appState = AppState.addEventListener('change', (state) => {
      if (!timeStickActivityAllowsWork(state, macCatalyst)) {
        epoch.current++; stop('Simulation stopped when the app left the foreground.');
        setInfo(null); setClock(null);
        void nativeTimeStick?.disconnect?.().catch(() => undefined);
      } else void refresh();
    });
    return () => {
      focused.current = false; epoch.current++; clearInterval(timer); appState.remove();
      stop('Simulation stopped when leaving Time Stick.'); setInfo(null); setClock(null);
      void nativeTimeStick?.disconnect?.().catch(() => undefined);
    };
  }, [refresh, stop]));

  useEffect(() => {
    if (!running) return;
    const timer = setInterval(() => {
      const engine = simulator.current;
      if (!engine) return;
      const next = engine.step();
      setSamples((s) => [...s, next].slice(-600));
      if (next.state === 'locked' && next.accepted) setFirstLockSeconds(first => first ?? next.seconds);
      if (lastState.current !== next.state) { log(`Simulated servo: ${next.state}.`); lastState.current = next.state; }
    }, 250);
    return () => clearInterval(timer);
  }, [running, log]);

  async function action(fn: () => Promise<void>) {
    if (busyRef.current) return;
    busyRef.current = true; setBusy(true); setMessage(null);
    try { await fn(); }
    catch (e) { if (mounted.current) setMessage(e instanceof Error ? e.message : String(e)); }
    finally { busyRef.current = false; if (mounted.current) setBusy(false); }
  }

  function changeMode(next: 'hardware' | 'simulation') {
    epoch.current++; stop(); setInfo(null); setClock(null); setMode(next);
    void nativeTimeStick?.disconnect?.().catch(() => undefined);
  }

  async function start() {
    if (mode !== 'simulation') throw new Error('Select Simulation to run the laboratory oscillator.');
    const engine = new TimingSimulation(config);
    const token = epoch.current;
    await nativeTimeStick?.disconnect?.();
    if (token !== epoch.current || !focused.current) return;
    setInfo(null); setClock(null);
    simulator.current = engine; setActiveConfig(engine.config); setSamples([]); setFirstLockSeconds(undefined);
    setRunId((id) => id + 1); setRunning(true); lastState.current = '';
    log(`Simulation started: ${config.ptp.role}, ${config.servo.kind}. No physical clock or network packets.`);
  }

  async function connect(host: string, port: number, wired: boolean) {
    if (mode !== 'hardware' || !nativeTimeStick) throw new Error('An Apple native build is required for the prototype service.');
    if (!host.trim() || !Number.isInteger(port) || port < 1 || port > 65535) throw new Error('Enter the documented host and port.');
    const token = ++epoch.current;
    setInfo(null); setClock(null);
    const value = await nativeTimeStick.connectPrototype(host.trim(), port, wired);
    if (token !== epoch.current || !focused.current) return;
    setInfo(value);
    log(`${value.simulated ? 'Simulated' : 'Device-reported'} prototype service: ${value.name}, ${value.chip}. Timing unverified.`);
  }

  async function command(fn: () => Promise<string>) {
    const token = epoch.current;
    try { const result = await fn(); if (token === epoch.current && mounted.current) { setMessage(result); log(result); } }
    catch (error) {
      setInfo(null); setClock(null); await nativeTimeStick?.disconnect?.().catch(() => undefined);
      throw error;
    }
  }

  async function readClock() {
    await command(async () => {
      if (!nativeTimeStick) throw new Error('Native service unavailable.');
      const token = epoch.current, value = await nativeTimeStick.readClock();
      if (token === epoch.current && mounted.current) setClock(`${value.seconds}.${String(value.nanoseconds).padStart(9, '0')}`);
      return `Clock read acknowledged, generation ${value.generation}. Timescale is unverified.`;
    });
  }

  async function save() {
    const valid = parseProfile(JSON.stringify(config));
    const next = [valid, ...profiles.filter((p) => p.name !== valid.name)].slice(0, 20);
    await AsyncStorage.setItem(storageKey, JSON.stringify(next)); setProfiles(next); setConfig(valid);
    setMessage('Profile saved on this device. Hardware settings were not changed.');
  }

  async function deleteProfile(name: string) {
    const next = profiles.filter((p) => p.name !== name);
    await AsyncStorage.setItem(storageKey, JSON.stringify(next)); setProfiles(next);
  }

  return { config, setConfig, profiles, loading, mode, changeMode, snapshot, snapshots, baseline,
    setBaseline: () => { if (snapshot) { setBaseline(snapshot.interfaces.map((i) => i.name)); log('Interface baseline captured.'); } },
    hardware, info, clock, running, runId, samples, firstLockSeconds, events, activeConfig, message, setMessage, busy, action, refresh,
    start, stop, connect, command, readClock, save, deleteProfile,
    disconnect: async () => { epoch.current++; await nativeTimeStick?.disconnect?.(); setInfo(null); setClock(null); log('Prototype service disconnected.'); },
    setReference: (v: boolean) => { simulator.current?.setReference(v); log(`Simulated reference ${v ? 'restored' : 'removed'}.`); },
    injectPhase: () => { simulator.current?.injectPhase(10_000); log('Injected +10,000 ns simulated phase disturbance.'); },
  };
}
