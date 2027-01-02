import AsyncStorage from '@react-native-async-storage/async-storage';
import { useFocusEffect } from 'expo-router';
import { useCallback, useEffect, useMemo, useRef, useState, type SetStateAction } from 'react';
import { AppState, Platform } from 'react-native';
import { timeStickActivityAllowsWork } from './activity';
import type { NetworkSnapshot } from './model';
import { nativeTimeStick } from './native';
import type { V3ClockState, V3Connection, V3LocalNetworkPreparation, V3LocalNetworkSendDiagnostic, V3LocalNetworkPathDiagnostic, V3RunStatus } from './native';
import { lifecycleAvailable, lifecycleCanStart, lifecycleRunView, unresolvedLifecycleStop,
  type LifecycleManagementConnection, type LifecycleRunStatus, type V3ServiceProtocol } from './v3-lifecycle';
import { defaultHardwareDraft, V3_PACKET_CHECKS, hardwareDraftForInterface, hardwareDraftForSnapshot, type V3HardwareDraft, ipv4Addresses, isUnicastIPv4, selectedInterfaceDefaults, validateHardwareDraft, v3Capabilities, v3Telemetry } from './v3-hardware';

import { requireV3DraftLinkIdle, type V3DraftLink } from './v3-draft-link';
import { decodeSavedV3Draft, encodeSavedV3Draft, V3_SAVED_DRAFT_KEY } from './v3-saved-draft';

const macCatalyst = Platform.OS === 'ios' && Platform.isMacCatalyst === true;

export function useV3Hardware(snapshot: NetworkSnapshot | null, enabled: boolean, log: (message: string) => void) {
  const [serviceProtocol, setServiceProtocol] = useState<V3ServiceProtocol>('v1');
  const lifecycleSupported = lifecycleAvailable(nativeTimeStick);
  const available = serviceProtocol === 'v2' ? lifecycleSupported :
    typeof nativeTimeStick?.v3Connect === 'function' && typeof nativeTimeStick?.v3RunStatus === 'function';
  const packetDiagnosticAvailable = available && (nativeTimeStick?.v3HostCapabilities?.packetDiagnostic ?? !macCatalyst);
  const localNetworkPreparationAvailable = macCatalyst && typeof nativeTimeStick?.v3PrepareLocalNetwork === 'function';
  const [localNetworkPreparation, setLocalNetworkPreparation] = useState<V3LocalNetworkPreparation | null>(null);
  const localUDPSendDiagnosticAvailable = macCatalyst && typeof nativeTimeStick?.v3DiagnoseLocalUDPSend === 'function';
  const [localUDPSendDiagnostic, setLocalUDPSendDiagnostic] = useState<V3LocalNetworkSendDiagnostic | null>(null);
  const localNetworkPathDiagnosticAvailable = macCatalyst && typeof nativeTimeStick?.v3DiagnoseLocalNetworkPath === 'function';
  const [localNetworkPathDiagnostic, setLocalNetworkPathDiagnostic] = useState<V3LocalNetworkPathDiagnostic | null>(null);
  const localSourcePathDiagnosticAvailable = macCatalyst && typeof nativeTimeStick?.v3DiagnoseLocalSourcePath === 'function';
  const [localSourcePathDiagnostic, setLocalSourcePathDiagnostic] = useState<V3LocalNetworkPathDiagnostic | null>(null);
  const [management, setManagement] = useState<LifecycleManagementConnection | null>(null);
  const [lifecycleStatus, setLifecycleStatus] = useState<LifecycleRunStatus | null>(null);
  const statusProtocol = useRef<V3ServiceProtocol>('v1');
  const [draftState, setDraftState] = useState(defaultHardwareDraft);
  const draftRevision = useRef(0);
  const saveQueue = useRef(Promise.resolve());
  const restoredDraft = useRef(false);
  const [preserveDraftAddresses, setPreserveDraftAddresses] = useState(false);
  const draft = useMemo(() => hardwareDraftForSnapshot(draftState, snapshot, preserveDraftAddresses), [draftState, snapshot, preserveDraftAddresses]);
  const setDraft = useCallback((value: SetStateAction<V3HardwareDraft>) => {
    draftRevision.current++;
    setDraftState((previous) => typeof value === 'function' ? value(hardwareDraftForSnapshot(previous, snapshot, preserveDraftAddresses)) : value);
  }, [snapshot, preserveDraftAddresses]);
  const [connection, setConnection] = useState<V3Connection | null>(null);
  const [clock, setClock] = useState<V3ClockState | null>(null);
  const [status, setStatus] = useState<V3RunStatus | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const focused = useRef(false), mounted = useRef(true), epoch = useRef(0), busyRef = useRef(false), polling = useRef(false);
  const currentEnabled = useRef(enabled);
  const lastStage = useRef('');
  const connectedRef = useRef(false);
  const needsIdentification = useRef(false);
  const isCurrent = useCallback((token: number) => mounted.current && focused.current && currentEnabled.current &&
    token === epoch.current && timeStickActivityAllowsWork(AppState.currentState, macCatalyst), []);

  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);

  useEffect(() => {
    if (restoredDraft.current) return;
    let active = true;
    const revision = draftRevision.current;
    void AsyncStorage.getItem(V3_SAVED_DRAFT_KEY).then((text) => {
      if (!active) return;
      restoredDraft.current = true;
      if (!text || draftRevision.current !== revision || busyRef.current || connectedRef.current) return;
      const saved = decodeSavedV3Draft(text);
      if (saved.protocol === 'v2' && !lifecycleSupported) return;
      setDraftState(saved.draft); setPreserveDraftAddresses(true); setServiceProtocol(saved.protocol);
      statusProtocol.current = saved.protocol;
    }).catch(() => {
      if (active) { restoredDraft.current = true; log('Saved hardware settings could not be restored. Enter or import a new draft.'); }
    });
    return () => { active = false; };
  }, [lifecycleSupported, log]);

  function savePreparedDraft(value: V3DraftLink) {
    let text: string;
    try { text = encodeSavedV3Draft(value); } catch { return; }
    saveQueue.current = saveQueue.current.then(() => AsyncStorage.setItem(V3_SAVED_DRAFT_KEY, text))
      .catch(() => log('Hardware settings could not be saved for the next launch.'));
  }

  const applyStatus = useCallback((value: V3RunStatus) => {
    const connected = value.connected && !needsIdentification.current;
    setStatus({ ...value, connected });
    connectedRef.current = connected;
    setConnection(connected ? value.connection ?? null : null);
    if (value.clock) setClock(value.clock);
    if (value.error) setError(value.error);
    if (value.stage && value.stage !== lastStage.current) { lastStage.current = value.stage; log(`Hardware: ${value.stage}`); }
  }, [log]);

  const applyLifecycleStatus = useCallback((value: LifecycleRunStatus) => {
    setLifecycleStatus(value);
    setManagement(value.connected && !needsIdentification.current ? value.management ?? null : null);
    setClock(null);
    applyStatus(lifecycleRunView(value));
  }, [applyStatus]);

  const poll = useCallback(async () => {
    if (!available || !focused.current || !currentEnabled.current || polling.current || busyRef.current || !timeStickActivityAllowsWork(AppState.currentState, macCatalyst)) return;
    polling.current = true;
    const token = epoch.current;
    try {
      if (statusProtocol.current === 'v2') {
        const value = await nativeTimeStick!.v3LifecycleRunStatus();
        if (isCurrent(token)) applyLifecycleStatus(value);
      } else {
        const value = await nativeTimeStick!.v3RunStatus();
        if (isCurrent(token)) applyStatus(value);
      }
    } catch (e) {
      if (isCurrent(token)) setError(e instanceof Error ? e.message : String(e));
    } finally { polling.current = false; }
  }, [available, applyStatus, applyLifecycleStatus, isCurrent]);

  const leave = useCallback(() => {
    epoch.current++; connectedRef.current = false; needsIdentification.current = true;
    // Cancellation retains the UDP owner session. Only explicit Disconnect closes it.
    if (available) void (statusProtocol.current === 'v2' ? nativeTimeStick!.v3LifecycleSuspend() : nativeTimeStick!.v3Suspend()).catch(() => undefined);
    if (mounted.current) { setConnection(null); setManagement(null); setClock(null); setStatus((value) => value ? { ...value, connected: false, running: false } : value); }
  }, [available]);

  useFocusEffect(useCallback(() => {
    focused.current = true;
    void poll();
    const timer = setInterval(() => void poll(), 500);
    const subscription = AppState.addEventListener('change', (state) => {
      if (!timeStickActivityAllowsWork(state, macCatalyst)) leave(); else void poll();
    });
    return () => { focused.current = false; clearInterval(timer); subscription.remove(); leave(); };
  }, [poll, leave]));
  useEffect(() => { currentEnabled.current = enabled; if (!enabled) leave(); }, [enabled, leave]);

  async function action(operation: () => Promise<void>) {
    if (busyRef.current) return;
    busyRef.current = true; setBusy(true); setError(null);
    const token = ++epoch.current;
    try { await operation(); }
    catch (e) {
      if (isCurrent(token)) { const message = e instanceof Error ? e.message : String(e); setError(message); log(`Hardware: ${message}`); }
    } finally { busyRef.current = false; if (mounted.current) setBusy(false); }
  }
  function requireNative() {
    if (!available || !nativeTimeStick || !currentEnabled.current || !focused.current || !timeStickActivityAllowsWork(AppState.currentState, macCatalyst)) throw new Error('This native Apple build is required for direct Time Stick control.');
    return nativeTimeStick;
  }
  async function prepareLocalNetwork() {
    const module = requireNative();
    if (!localNetworkPreparationAvailable || !module.v3PrepareLocalNetwork) throw new Error('This preparation step requires the updated Mac app.');
    if (connectedRef.current || status?.running) throw new Error('Stop and disconnect the timing service before preparing network access.');
    const token = epoch.current;
    const value = await module.v3PrepareLocalNetwork({ interfaceName: draft.interfaceName });
    if (isCurrent(token)) { setLocalNetworkPreparation(value); log(value.message); }
  }
  async function diagnoseLocalUDPSend() {
    const module = requireNative();
    if (!localUDPSendDiagnosticAvailable || !module.v3DiagnoseLocalUDPSend) throw new Error('This diagnostic requires the updated Mac app.');
    if (connectedRef.current || status?.running) throw new Error('Stop and disconnect the timing service before checking local UDP submission.');
    const token = epoch.current;
    const value = await module.v3DiagnoseLocalUDPSend({ interfaceName: draft.interfaceName });
    if (isCurrent(token)) { setLocalUDPSendDiagnostic(value); log('Local UDP comparison recorded. Packet delivery and timing service remain unverified.'); }
  }
  async function diagnoseLocalNetworkPath() {
    const module = requireNative();
    if (!localNetworkPathDiagnosticAvailable || !module.v3DiagnoseLocalNetworkPath) throw new Error('This diagnostic requires the updated Mac app.');
    if (connectedRef.current || status?.running) throw new Error('Stop and disconnect the timing service before inspecting its local network path.');
    const token = epoch.current;
    const value = await module.v3DiagnoseLocalNetworkPath({ interfaceName: draft.interfaceName });
    if (isCurrent(token)) { setLocalNetworkPathDiagnostic(value); log(value.message); }
  }
  async function diagnoseLocalSourcePath() {
    const module = requireNative();
    if (!localSourcePathDiagnosticAvailable || !module.v3DiagnoseLocalSourcePath) throw new Error('This diagnostic requires the updated Mac app.');
    if (connectedRef.current || status?.running) throw new Error('Stop and disconnect the timing service before inspecting its bound IPv4 path.');
    const token = epoch.current;
    const value = await module.v3DiagnoseLocalSourcePath({ interfaceName: draft.interfaceName, localIPv4: draft.localIPv4 });
    if (isCurrent(token)) { setLocalSourcePathDiagnostic(value); log(value.message); }
  }
  async function identify() {
    const module = requireNative();
    const item = snapshot?.interfaces.find((i) => i.name === draft.interfaceName);
    if (!item?.isUp || !ipv4Addresses(item).length) {
      throw new Error('Select the Time Stick interface after it has an IPv4 address. Ethernet visibility alone does not confirm timing firmware.');
    }
    const token = epoch.current;
    if (serviceProtocol === 'v2') {
      if (!item.addresses.includes(draft.localIPv4) || !isUnicastIPv4(draft.localIPv4)) throw new Error('Choose the selected interface’s exact local IPv4 address before identifying v2.');
      const value = await module.v3LifecycleIdentify({ interfaceName: draft.interfaceName, localIPv4: draft.localIPv4 });
      if (!isCurrent(token)) return;
      statusProtocol.current = 'v2'; needsIdentification.current = false;
      setDraft(draft); setManagement(value); setConnection(null); setClock(null); connectedRef.current = true;
      log(`Hardware TSV3 v2 reports READY on ${value.interfaceName}. Timing has not started.`);
      const current = await module.v3LifecycleRunStatus();
      if (isCurrent(token)) applyLifecycleStatus(current);
      return;
    }
    const value = await module.v3Connect({ interfaceName: draft.interfaceName });
    if (!isCurrent(token)) return;
    statusProtocol.current = 'v1'; needsIdentification.current = false; setDraft(draft); setConnection(value); setManagement(null); connectedRef.current = true;
    log(`Hardware TSV3 identified on ${value.interfaceName}; capability mask ${value.rawCapabilities}.`);
    const current = await module.v3RunStatus();
    if (isCurrent(token)) applyStatus(current);
  }
  async function readClock() {
    const module = requireNative();
    if (serviceProtocol === 'v2') throw new Error('READY does not provide a clock sample. Timing is acquired only by an explicit v2 run.');
    if (!connectedRef.current || status?.running) throw new Error('Identify the service and stop the follower before a manual clock read.');
    const token = epoch.current;
    const value = await module.v3ReadClock();
    if (isCurrent(token)) { setClock(value); log('Hardware clock read verified. Timescale is not assumed to be UTC.'); }
  }
  async function start() {
    const module = requireNative();
    const errors = validateHardwareDraft(draft, snapshot);
    if (errors.length) throw new Error(errors.join('\n'));
    savePreparedDraft({ protocol: serviceProtocol, draft });
    if (serviceProtocol === 'v2' ? !lifecycleCanStart(management, draft.interfaceName, draft.localIPv4) :
      !connection || connection.interfaceName !== draft.interfaceName || !v3Capabilities(connection.rawCapabilities).follower) {
      throw new Error(serviceProtocol === 'v2' ? 'Identify READY on this interface and local IPv4 before explicitly starting timing.' : 'Identify a full-capability TSV3 service on this interface before starting the follower.');
    }
    const token = epoch.current;
    const options = { masterClockIdentityHex: draft.masterClockIdentity.toLowerCase(),
      masterPort: draft.masterPort, domain: draft.domain, localMAC: draft.localMAC.toLowerCase(),
      peerMAC: draft.peerMAC.toLowerCase(), localIPv4: draft.localIPv4, peerIPv4: draft.peerIPv4,
      seconds: draft.seconds, initializeEpoch: draft.initializeEpoch };
    if (serviceProtocol === 'v2') {
      await module.v3LifecycleStartFollower(options);
      if (!isCurrent(token)) { void module.v3LifecycleStopFollower().catch(() => undefined); return; }
      statusProtocol.current = 'v2'; setManagement(null);
      const current = await module.v3LifecycleRunStatus();
      if (isCurrent(token)) { applyLifecycleStatus(current); log('Explicit v2 START requested. Actual timing capabilities are checked after acquisition.'); }
      return;
    }
    await module.v3StartFollower(options);
    if (!isCurrent(token)) { void module.v3StopFollower().catch(() => undefined); return; }
    const current = await module.v3RunStatus();
    if (isCurrent(token)) { applyStatus(current); log('Bounded hardware PI follower started.'); }
  }
  async function stop() {
    const token = epoch.current;
    if (statusProtocol.current === 'v2') {
      const value = await requireNative().v3LifecycleStopFollower();
      if (isCurrent(token)) applyLifecycleStatus(value);
      return;
    }
    const value = await requireNative().v3StopFollower();
    if (isCurrent(token)) applyStatus(value);
  }
  async function disconnect() {
    const token = epoch.current, module = requireNative();
    if (statusProtocol.current === 'v2') {
      const value = await module.v3LifecycleDisconnect();
      if (!isCurrent(token)) return;
      connectedRef.current = false; needsIdentification.current = true;
      setManagement(null); setConnection(null); setClock(null); applyLifecycleStatus(value);
      log(unresolvedLifecycleStop(value) ? 'V2 socket closed; timing cleanup remains unresolved.' : 'V2 connection closed. STOP evidence remains separate from independent hardware cleanup.');
      return;
    }
    await module.v3Disconnect();
    if (!isCurrent(token)) return;
    connectedRef.current = false; needsIdentification.current = true; setConnection(null); setClock(null);
    const value = await module.v3RunStatus();
    if (isCurrent(token)) { applyStatus(value); log('Hardware service disconnected. A finite firmware session may require restarting the device service.'); }
  }
  async function packetCheck(length: keyof typeof V3_PACKET_CHECKS = 'short') {
    const module = requireNative();
    if (!packetDiagnosticAvailable) throw new Error('This Mac app cannot bind privileged UDP port 319 for the packet-only check. The firmware-backed hardware follower uses a separate transport.');
    if (typeof module.v3StartPacketDiagnostic !== 'function') throw new Error('This native build does not include the IPv4 packet diagnostic.');
    const item = snapshot?.interfaces.find((i) => i.name === draft.interfaceName);
    if (!item?.isUp || !ipv4Addresses(item).length) throw new Error('Select the Time Stick interface after IPv4 is available.');
    if (!isUnicastIPv4(draft.peerIPv4) || item.addresses.includes(draft.peerIPv4)) throw new Error('Enter a different peer IPv4 address on the Ethernet cable.');
    const token = epoch.current;
    await module.v3StartPacketDiagnostic({ interfaceName: draft.interfaceName, peerIPv4: draft.peerIPv4, ...V3_PACKET_CHECKS[length] });
    statusProtocol.current = 'v1';
    if (!isCurrent(token)) { void module.v3StopFollower().catch(() => undefined); return; }
    setManagement(null); setLifecycleStatus(null);
    const value = await module.v3RunStatus();
    if (isCurrent(token)) { applyStatus(value); log('Bounded IPv4 packet diagnostic started. Local submission is not proof of peer reception or hardware timestamping.'); }
  }
  function applyDraftLink(value: V3DraftLink) {
    requireV3DraftLinkIdle({ hardwareMode: currentEnabled.current, busy: busyRef.current || !!status?.running,
      hasSession: !!(connection || management || connectedRef.current || status?.connection || status?.runId || lifecycleStatus?.management || lifecycleStatus?.runId) });
    if (value.protocol === 'v2' && !lifecycleSupported) throw new Error('This build does not include the v2 lifecycle path.');
    // Draft state only: no connect, disconnect, clock or run operation is invoked.
    draftRevision.current++;
    setDraftState({ ...value.draft }); setPreserveDraftAddresses(true);
    statusProtocol.current = value.protocol; setServiceProtocol(value.protocol); setError(null);
    savePreparedDraft(value);
  }
  function selectInterface(name: string) {
    if (connection || management || status?.running || busyRef.current) return;
    setDraft((current) => hardwareDraftForInterface(current, snapshot, name, preserveDraftAddresses));
  }
  function useInterfaceAddresses() {
    if (status?.running) return;
    setPreserveDraftAddresses(false);
    setDraft((current) => ({ ...current, ...selectedInterfaceDefaults(snapshot, current.interfaceName) }));
  }
  async function selectProtocol(value: V3ServiceProtocol) {
    if (value === serviceProtocol || status?.running) return;
    if (value === 'v2' && !lifecycleSupported) throw new Error('This native build does not contain the explicit v2 lifecycle path.');
    const module = requireNative(), token = epoch.current;
    if (statusProtocol.current === 'v2') {
      const result = await module.v3LifecycleDisconnect();
      if (!isCurrent(token)) return;
      applyLifecycleStatus(result);
      if (unresolvedLifecycleStop(result)) throw new Error('The previous STOP is unresolved. Its evidence is retained; changing protocols was refused.');
    } else { await module.v3Disconnect(); }
    if (!isCurrent(token)) return;
    draftRevision.current++;
    statusProtocol.current = value; setServiceProtocol(value);
    connectedRef.current = false; needsIdentification.current = true;
    setConnection(null); setManagement(null); setClock(null); setStatus(null); setLifecycleStatus(null);
  }
  return { localSourcePathDiagnosticAvailable, localSourcePathDiagnostic, diagnoseLocalSourcePath, localNetworkPathDiagnosticAvailable, localNetworkPathDiagnostic, diagnoseLocalNetworkPath, localUDPSendDiagnosticAvailable, localUDPSendDiagnostic, diagnoseLocalUDPSend, available, packetDiagnosticAvailable, localNetworkPreparationAvailable, localNetworkPreparation, prepareLocalNetwork,
    draft, setDraft, connection, clock, status, error, busy, action, identify, readClock, start, stop,
    disconnect, packetCheck, selectInterface, useInterfaceAddresses, applyDraftLink, serviceProtocol, selectProtocol, lifecycleSupported, management, lifecycleStatus,
    canStart: serviceProtocol === 'v2' ? lifecycleCanStart(management, draft.interfaceName, draft.localIPv4) : v3Capabilities(connection?.rawCapabilities).follower,
    exportIdentify: () => {
      const module = requireNative();
      if (!module.v3ExportIdentifyDiagnostic) throw new Error('This build does not export Identify diagnostics.');
      return module.v3ExportIdentifyDiagnostic();
    },
    exportRun: () => statusProtocol.current === 'v2' ? requireNative().v3LifecycleExportRun() : requireNative().v3ExportRun(),
    samples: v3Telemetry(status?.samples ?? []), errors: validateHardwareDraft(draft, snapshot),
    capabilities: v3Capabilities(connection?.rawCapabilities), running: status?.running ?? false };
}
