import { useCallback, useEffect, useRef, useState } from 'react';
import { canStartIncluded } from './included-update';
import { FactorySetupPanel } from './factory-setup-panel';
import { AppState, View } from 'react-native';
import { useFocusEffect } from 'expo-router';
import * as Application from 'expo-application';
import Constants from 'expo-constants';
import { chooseRAMPackage } from './import-ram';
import { includedRAMPackage, INCLUDED_RAM_PAYLOAD_SHA256 } from './included-ram';
import { ActionButton, FormField } from '@/components/forms';
import { Text } from '@/components/text';
import { Choices, Metric, Panel, labStyles as s } from './components';
import { nativeTimeStick, type NCMTimingOptions, type RAMFirmwareSummary, type RAMFirmwareProgress } from './native';
import { nativeFirmwareReleaseService } from './firmware-service';
import type { FirmwareDevice } from './firmware-update';
import type { VerifiedFirmwareRelease } from './firmware-catalog';
import type { MIDITimingController } from './use-midi-timing';
import { PersistentFirmwareUpdate } from './firmware-install-panel';
import { waitForRAMBootstrap } from './ram-attachment';
import { timeStickErrorMessage } from './errors';
import { nativeRAMFirmwareReleaseService } from './ram-firmware-service';
import type { RAMReleaseDevice, VerifiedRAMRelease } from '../../../../../packages/timestick-firmware/ram-catalog';
import { ramPackageCache, type RAMCacheOrigin } from './ram-package-cache';
import { ramPackageStorage } from './ram-package-storage';
import { ramLoadReceipts, type RAMLoadReceipt } from './ram-load-receipts';
import { ramLoadReceiptStorage } from './ram-load-receipt-storage';
import { discoverRAMLoadTarget, loadRAMForSelectedDevice, selectedRAMLoadTarget } from './ram-load-target';
import type { RAMLoadTarget } from '../../../../../packages/timestick-client/ram-input';

const packageCache = ramPackageCache(ramPackageStorage, json => {
  if (!nativeTimeStick?.ramFirmwareInspect) throw new Error('Update Time Card Studio to verify saved RAM firmware.');
  return nativeTimeStick.ramFirmwareInspect(json);
});
const loadReceipts = ramLoadReceipts(ramLoadReceiptStorage);
type SelectedRAMFile = { json: string; summary: RAMFirmwareSummary; hosted?: { release: VerifiedRAMRelease; device: RAMReleaseDevice } };

export function TimeStickFirmwarePanel({ controller: c }: { controller: MIDITimingController }) {
  const [echoPeer, setEchoPeer] = useState('169.254.2.1');
  const [echoMessage, setEchoMessage] = useState('');
  const [device, setDevice] = useState<FirmwareDevice | null>(null);
  const [channel, setChannel] = useState<'stable' | 'beta'>('stable');
  const [release, setRelease] = useState<VerifiedFirmwareRelease | null>(null);
  const [message, setMessage] = useState('Connect Time Stick to check its installed firmware and available updates.');
  const [file, setFile] = useState<SelectedRAMFile | null>(null);
  const [ramDevice, setRAMDevice] = useState<RAMReleaseDevice | null>(null);
  const [ramRelease, setRAMRelease] = useState<VerifiedRAMRelease | null>(null);
  const [ramMessage, setRAMMessage] = useState('');
  const [cacheReady, setCacheReady] = useState(false), [cachePresent, setCachePresent] = useState(false);
  const [savedHosted, setSavedHosted] = useState<{ json: string; origin: Extract<RAMCacheOrigin, { kind: 'hosted' }> } | null>(null);
  const [sources, setSources] = useState<{ id: number; name: string }[]>([]);
  const [selected, setSelected] = useState<number | null>(null);
  const [progress, setProgress] = useState<RAMFirmwareProgress | null>(null);
  const [loading, setLoading] = useState(false);
  const [waiting, setWaiting] = useState(false);
  const [showRAM, setShowRAM] = useState(false);
  const [lastLoad, setLastLoad] = useState<RAMLoadReceipt | null>(null), [receiptWarning, setReceiptWarning] = useState('');
  const mounted = useRef(true), focused = useRef(true), loadingRef = useRef(false), checked = useRef<string | null>(null);
  const receiptID = useRef<string | null>(null), lastProgress = useRef<RAMFirmwareProgress | null>(null);
  const cancelledWait = useRef(false);
  const busy = c.busy || !!c.status?.commandBusy;
  const idle = c.transport === 'midi' && c.status?.connected && !c.status.mayOwnActiveRun && !c.status.gnss?.mayOwnRX && !c.status.shutdownError;
  const options = { appVersion: Application.nativeApplicationVersion ?? Constants.expoConfig?.version ?? '0.0.0', channel };
  function receiptFailure(error: unknown) {
    if (mounted.current) setReceiptWarning(`Load receipt could not be saved: ${timeStickErrorMessage(error)}`);
  }
  function observeReceipt(value: RAMFirmwareProgress, source: 'app' | 'native-status' = 'native-status') {
    const id = receiptID.current; if (!id) return;
    void loadReceipts.observe(id, value, source).then(receipt => { if (mounted.current) setLastLoad(receipt); }).catch(receiptFailure);
  }
  function observeLifecycle(phase: string) {
    const previous = lastProgress.current;
    observeReceipt({ phase, completedBytes: previous?.completedBytes ?? 0, totalBytes: previous?.totalBytes ?? file?.summary.bytes ?? 0 }, 'app');
  }
  useEffect(() => {
    let active = true;
    void loadReceipts.read().then(records => { if (active) setLastLoad(records[0] ?? null); }).catch(error => { if (active) receiptFailure(error); });
    return () => { active = false; };
  }, []);
  useEffect(() => {
    let active = true;
    void packageCache.restore().then(saved => {
      if (!active || !saved) return;
      setCachePresent(true); setShowRAM(true);
      if (saved.origin.kind === 'local') {
        setFile({ json: saved.json, summary: saved.summary });
        setRAMMessage('Saved RAM package verified. Choose Load timing firmware, then connect your Time Stick when ready.');
      } else {
        setSavedHosted({ json: saved.json, origin: saved.origin });
        setRAMMessage('A downloaded RAM release is saved. Check its current publication before restoring it.');
      }
    }).catch(error => {
      if (active) { setCachePresent(true); setShowRAM(true); setRAMMessage(`Saved RAM package was not restored: ${timeStickErrorMessage(error)}`); }
    }).finally(() => { if (active) setCacheReady(true); });
    return () => { active = false; };
  }, []);
  useEffect(() => {
    mounted.current = true;
    const subscription = AppState.addEventListener('change', state => {
      if (state !== 'active') { observeLifecycle(`app-${state}`); cancelledWait.current = true; if (loadingRef.current) void nativeTimeStick?.ramFirmwareCancel?.(); }
    });
    return () => { observeLifecycle('panel-unmounted'); mounted.current = false; cancelledWait.current = true; subscription.remove(); if (loadingRef.current) void nativeTimeStick?.ramFirmwareCancel?.(); };
  }, []);
  useFocusEffect(useCallback(() => {
    focused.current = true;
    return () => {
      focused.current = false; observeLifecycle('panel-blurred'); cancelledWait.current = true;
      if (loadingRef.current) void nativeTimeStick?.ramFirmwareCancel?.();
    };
  }, []));
  useEffect(() => {
    if (!loading) return;
    let pending = false;
    const timer = setInterval(() => {
      if (pending) return;
      pending = true;
      void nativeTimeStick?.ramFirmwareStatus?.().then(value => { lastProgress.current = value; observeReceipt(value); if (mounted.current) setProgress(value); })
        .catch(() => undefined).finally(() => { pending = false; });
    }, 150);
    return () => clearInterval(timer);
  }, [loading]);
  async function check() {
    setRelease(null); setDevice(null); setMessage('Checking the installed firmware...');
    if (!nativeTimeStick?.midiFirmwareInfo) throw new Error('Firmware discovery is unavailable in this app build.');
    const info = await nativeTimeStick.midiFirmwareInfo();
    if (!mounted.current) return;
    if (info.status !== 'available') { setMessage(info.reason); return; }
    setDevice(info.device);
    try {
      const service = await nativeFirmwareReleaseService(options), found = await service.check(info.device);
      if (!mounted.current) return;
      setRelease(found.recommended);
      setMessage(found.recommended ? `Firmware ${found.recommended.manifest.imageVersion} is available.` :
        found.appUpdateRequired ? 'A firmware release requires a newer Time Card Studio app.' :
        found.updaterRequired ? 'A firmware release requires a newer device bootstrap.' : 'No newer compatible firmware was found in the verified catalog.');
    } catch (error) {
      if (mounted.current) setMessage(`Installed version ${info.device.imageVersion}. ${timeStickErrorMessage(error)}`);
    }
  }
  useEffect(() => {
    const id = c.status?.sessionID;
    if (!id || !idle || busy || checked.current === id) return;
    checked.current = id;
    void c.action(check);
  });
  async function selectFile() {
    const json = await chooseRAMPackage();
    if (json === null || !mounted.current) return;
    const saved = await packageCache.save(json);
    if (mounted.current) { setFile({ json, summary: saved.summary }); setCachePresent(saved.persisted); setSavedHosted(null); setRAMMessage(saved.persisted ? 'RAM package verified and saved privately on this device. Choose Load timing firmware to identify and load your stick automatically.' : 'RAM package verified for this app session. Private storage is unavailable in this build.'); }
  }
  async function selectIncluded() {
    const json = includedRAMPackage();
    const saved = await packageCache.save(json);
    if (!mounted.current) return;
    setFile({ json, summary: saved.summary }); setCachePresent(saved.persisted); setSavedHosted(null);
    setRAMDevice(null); setRAMRelease(null);
    setRAMMessage('Included timing firmware verified. Choose Load timing firmware when ready. The stick must have a compatible bootstrap; this loads RAM only.');
  }
  async function scan() {
    const next = await nativeTimeStick?.midiSources?.() ?? [];
    if (!mounted.current) return;
    setSources(next); setSelected(next.length === 1 ? next[0].id : null); setRAMRelease(null); setRAMDevice(null); setRAMMessage('');
    setMessage(next.length ? 'Select the Time Stick bootstrap. The device must admit this exact package before any RAM writes.' : 'No USB MIDI device found. A stock Ethernet-only Time Stick needs initial bootstrap setup.');
  }
  async function checkRAM() {
    if (selected === null || !nativeTimeStick?.ramFirmwareInfo) return;
    setRAMRelease(null); setRAMDevice(null); setRAMMessage('Reading the bootstrap identity...');
    const found = await nativeTimeStick.ramFirmwareInfo(selected);
    if (!mounted.current) return;
    setRAMDevice(found);
    if (!found.signedRAMSupported) { setRAMMessage('This bootstrap does not yet admit signed RAM releases. Its existing pinned package can still be selected below.'); return; }
    const service = await nativeRAMFirmwareReleaseService(options), catalog = await service.check(found);
    if (!mounted.current) return;
    setRAMRelease(catalog.recommended);
    setRAMMessage(catalog.recommended ? `Timing firmware ${catalog.recommended.manifest.imageVersion} is available for ${found.serial}.` :
      catalog.appUpdateRequired ? 'A timing release requires a newer Time Card Studio app.' : catalog.bootstrapRequired ? 'A timing release requires a qualified, compatible bootstrap.' : 'No compatible signed RAM release is currently published.');
  }
  async function downloadRAM() {
    if (!ramRelease || !ramDevice || !nativeTimeStick?.ramFirmwareInspect) return;
    const service = await nativeRAMFirmwareReleaseService(options), downloaded = await service.download(ramRelease, ramDevice);
    const saved = await packageCache.save(downloaded.json, { kind: 'hosted', packageSHA256: downloaded.release.packageSHA256, device: ramDevice });
    if (!mounted.current) return;
    setFile({ json: downloaded.json, summary: saved.summary, hosted: { release: downloaded.release, device: ramDevice } });
    setCachePresent(saved.persisted); setSavedHosted(null);
    setRAMMessage(`Timing firmware downloaded and verified${saved.persisted ? ', with a private local copy saved' : ' for this app session'}. Choose Load timing firmware when ready.`);
  }
  async function restoreHosted() {
    if (!savedHosted) return;
    const summary = await packageCache.verify(savedHosted.json), service = await nativeRAMFirmwareReleaseService(options);
    const targetDevice = ramDevice ?? savedHosted.origin.device;
    const restored = await service.restoreCached(savedHosted.json, savedHosted.origin.packageSHA256, targetDevice);
    if (!mounted.current) return;
    setFile({ json: restored.json, summary, hosted: { release: restored.release, device: targetDevice } });
    setSavedHosted(null); setRAMMessage('Saved release and current publication verified. Choose Load timing firmware when ready.');
  }
  async function clearSaved() {
    await packageCache.clear();
    if (mounted.current) { setFile(null); setCachePresent(false); setSavedHosted(null); setProgress(null); setRAMMessage('Saved RAM package removed. Firmware already running on a connected stick is unchanged.'); }
  }
  async function checkEthernet() {
    if (!nativeTimeStick?.ethernetBootstrapDevices || !nativeTimeStick.ethernetForwardingCheck) throw new Error('Ethernet diagnostics are unavailable in this build.');
    setEchoMessage('Finding the connected Ethernet stick...');
    const found = await nativeTimeStick.ethernetBootstrapDevices();
    if (found.devices.length !== 1) throw new Error('Connect exactly one Time Stick running compatible Ethernet firmware before testing.');
    setEchoMessage('Testing 120 packets through the cable. Keep Time Card Studio visible.');
    const report = await nativeTimeStick.ethernetForwardingCheck({ ...found.devices[0], peerIPv4: echoPeer.trim() });
    setEchoMessage(`${report.state === 'passed' ? 'Passed' : 'Test incomplete'}: ${report.received}/${report.sent} echoed packets, ${report.rejected} rejected replies. ${report.medianRTTMilliseconds !== undefined ? `Median round trip ${report.medianRTTMilliseconds.toFixed(2)} ms. ` : ''}${report.error ?? ''} Report saved on this device.`);
  }
  async function prepareLoad(fileToLoad = file) {
    const file = fileToLoad;
    if (!file) throw new Error('Choose a verified RAM package first.');
    const summary = await packageCache.verify(file.json);
    const targetDevice = ramDevice ?? file.hosted?.device;
    const target = selectedRAMLoadTarget(summary, targetDevice);
    if (target && !nativeTimeStick?.ramFirmwareLoadForDevice) throw new Error('Update Time Card Studio to load signed RAM firmware for the selected Time Stick.');
    if (file.hosted) {
      const service = await nativeRAMFirmwareReleaseService(options);
      await service.recheck(file.hosted.release, targetDevice!);
    }
    return target;
  }
  async function load(id = selected, publicationPrepared = false, preparedTarget?: RAMLoadTarget, discoveryReceipt?: RAMLoadReceipt, fileToLoad = file) {
    const file = fileToLoad;
    if (!file || id === null || !nativeTimeStick?.ramFirmwareLoad) throw new Error('Select a verified package and connected Time Stick before loading.');
    const requireForeground = () => {
      if (!mounted.current || !focused.current || AppState.currentState !== 'active') throw new Error('Loading cancelled before transfer. Keep Time Card Studio open and choose Load timing firmware again.');
    };
    requireForeground();
    setRAMMessage('Preparing the signed RAM transfer...');
    const target = publicationPrepared ? preparedTarget : await prepareLoad(file);
    const summary = await packageCache.verify(file.json);
    requireForeground();
    // This durable intent precedes the native call, including any activation.
    if (discoveryReceipt && (discoveryReceipt.endpoint.id !== id || discoveryReceipt.image.sha256 !== summary.sha256)) throw new Error('The discovered device or package changed before loading. Start a new loading request.');
    const receipt = discoveryReceipt ?? await loadReceipts.begin(summary, { id, name: sources.find(source => source.id === id)?.name ?? null });
    receiptID.current = receipt.id; lastProgress.current = null;
    if (mounted.current) { setLastLoad(receipt); setReceiptWarning(''); }
    if (!mounted.current || !focused.current || AppState.currentState !== 'active') {
      try { await loadReceipts.finish(receipt.id, { error: 'The app left the foreground before the native load started. No load was submitted.' }); } catch (error) { receiptFailure(error); }
      receiptID.current = null;
      throw new Error('Loading cancelled before transfer. Keep Time Card Studio open and choose Load timing firmware again.');
    }
    loadingRef.current = true; setLoading(true); setProgress(null);
    try {
      const result = await loadRAMForSelectedDevice(nativeTimeStick, id, file.json, summary, target);
      try {
        const final = await loadReceipts.finish(receipt.id, { result });
        if (mounted.current) setLastLoad(final);
      } catch (error) { receiptFailure(error); }
      if (mounted.current) {
        const outcome = result.activationAcknowledged ? 'Transfer verified and activation acknowledged. Keep Time Stick plugged in, then tap Connect Time Stick to check its timing controls before starting PTP.' : 'Activation was not confirmed. Reconnect and check Time Stick.';
        setMessage(outcome); setRAMMessage(outcome);
      }
      loadingRef.current = false; if (mounted.current) setLoading(false);
      // Enumeration is read-only. Seeing a MIDI source does not verify its boot.
      if (result.activationAcknowledged && nativeTimeStick.midiSources) {
        for (let sample = 0; sample < 3; sample++) {
          await new Promise(resolve => setTimeout(resolve, 1000));
          if (!mounted.current || !focused.current || AppState.currentState !== 'active') break;
          try {
            const sourcesAfter = await nativeTimeStick.midiSources();
            const observed = await loadReceipts.enumerate(receipt.id, sourcesAfter);
            if (mounted.current) setLastLoad(observed);
          } catch (error) { receiptFailure(error); break; }
        }
      }
    } catch (error) {
      if (mounted.current) setRAMMessage(timeStickErrorMessage(error));
      try { const final = await loadReceipts.finish(receipt.id, { error }); if (mounted.current) setLastLoad(final); }
      catch (saveError) { receiptFailure(saveError); }
      throw error;
    } finally { receiptID.current = null; loadingRef.current = false; if (mounted.current) setLoading(false); }
  }
  async function loadAfterReconnect(fileToLoad = file, automatic = false) {
    const file = fileToLoad;
    if (!file || !nativeTimeStick?.midiSources || !nativeTimeStick.ramFirmwareLoad || AppState.currentState !== 'active') return;
    const summary = await packageCache.verify(file.json);
    const knownDevice = automatic ? undefined : ramDevice ?? file.hosted?.device;
    // Publication checks finish before waiting. Identity is read from the actual
    // bootstrap, then the native loader checks that identity again before CLAIM.
    let target = knownDevice || summary.packageKind !== 'signed' ? await prepareLoad() : undefined;
    if (summary.packageKind === 'signed' && !nativeTimeStick.ramFirmwareInfo) throw new Error('Update Time Card Studio to identify the Time Stick bootstrap.');
    if (!mounted.current || AppState.currentState !== 'active') return;
    cancelledWait.current = false; setWaiting(true);
    const waitingMessage = `Ready to load ${target ? target.serial : 'your Time Stick'}. Connect it whenever you are ready and keep Time Card Studio open. Compatible Ethernet firmware switches to the loader automatically. Older Ethernet firmware needs one reconnect. Time Card Studio handles identification and loading.`;
    setMessage(waitingMessage); setRAMMessage(waitingMessage);
    let discoveryReceipt: RAMLoadReceipt | undefined;
    let ethernetTarget: NCMTimingOptions | undefined;
    try {
      // Retry discovery while the OS brings up the USB network. A handoff is
      // submitted at most once, and never if a MIDI source appeared meanwhile.
      const cancelled = () => cancelledWait.current || !mounted.current || !focused.current || AppState.currentState !== 'active';
      const id = await waitForRAMBootstrap({ sources: () => nativeTimeStick!.midiSources!(),
        acceptExisting: true, timeoutMilliseconds: 300_000, cancelled,
        requestBootstrap: async () => {
          if (!nativeTimeStick?.ethernetBootstrapDevices || !nativeTimeStick.ethernetEnterBootstrap) return false;
          const result = await nativeTimeStick.ethernetBootstrapDevices();
          if (cancelled()) throw new Error('Loading cancelled before switching Ethernet mode.');
          const midi = await nativeTimeStick.midiSources!();
          if (cancelled()) throw new Error('Loading cancelled before switching Ethernet mode.');
          if (midi.some(source => /^(AX88279A|Time\s*Stick)(?:\b|$)/i.test(source.name))) return false;
          const candidates = result.devices.filter(item => !target || item.deviceMAC === target.mac);
          if (candidates.length > 1) throw new Error('More than one compatible Ethernet stick is connected. Select the intended device before loading.');
          ethernetTarget = candidates[0];
          if (!ethernetTarget) return false;
          setRAMMessage('Switching Time Stick from Ethernet to its firmware loader. Keep it plugged in.');
          const switched = await nativeTimeStick.ethernetEnterBootstrap(ethernetTarget);
          if (!switched.activationAcknowledged || switched.deviceMAC !== ethernetTarget.deviceMAC) throw new Error('The selected Time Stick did not acknowledge bootstrap activation. No reset retry was sent.');
          return true;
        } });
      if (cancelledWait.current || !mounted.current || AppState.currentState !== 'active') throw new Error('Bootstrap discovery cancelled. Keep Time Card Studio open and start a new loading request.');
      // Save the attempt before the read-only QUERY, not only before CLAIM.
      // Otherwise a bootstrap timeout leaves an older receipt on screen.
      discoveryReceipt = await loadReceipts.begin(summary, { id, name: sources.find(source => source.id === id)?.name ?? null });
      receiptID.current = discoveryReceipt.id; lastProgress.current = null;
      setLastLoad(discoveryReceipt); setReceiptWarning('');
      if (summary.packageKind === 'signed') {
        const progress = { phase: 'identifying-bootstrap', completedBytes: 0, totalBytes: summary.bytes };
        setLastLoad(await loadReceipts.observe(discoveryReceipt.id, progress, 'app'));
        setRAMMessage('Reading the connected bootstrap identity...');
        const identified = await discoverRAMLoadTarget(summary, () => nativeTimeStick!.ramFirmwareInfo!(id), target);
        if (cancelledWait.current || !mounted.current || AppState.currentState !== 'active') throw new Error('Bootstrap discovery cancelled before transfer. Keep Time Card Studio open and start a new loading request.');
        if (ethernetTarget && identified.target.mac !== ethernetTarget.deviceMAC) throw new Error('The MIDI bootstrap does not match the Ethernet stick that was selected. No RAM firmware was sent.');
        target = identified.target; setRAMDevice(identified.device);
      }
      setWaiting(false); setSelected(id);
      setRAMMessage('Bootstrap identified. Loading the verified timing firmware...');
      await load(id, true, target, discoveryReceipt, file);
    } catch (error) {
      if (discoveryReceipt) {
        try { const final = await loadReceipts.finish(discoveryReceipt.id, { error }); if (mounted.current) setLastLoad(final); }
        catch (saveError) { receiptFailure(saveError); }
      }
      if (mounted.current) setRAMMessage(timeStickErrorMessage(error));
      throw error;
    } finally { receiptID.current = null; if (mounted.current) setWaiting(false); }
  }
  useEffect(() => c.registerAutomaticLoader({
    load: async () => {
      const json = includedRAMPackage(), saved = await packageCache.save(json);
      if (!mounted.current || !focused.current || AppState.currentState !== 'active') throw new Error('Connection cancelled.');
      const included = { json, summary: saved.summary };
      setFile(included); setCachePresent(saved.persisted); setSavedHosted(null); setRAMDevice(null); setRAMRelease(null);
      await loadAfterReconnect(included, true);
    },
    cancel: () => { cancelledWait.current = true; void nativeTimeStick?.ramFirmwareCancel?.(); },
  }));
  return <Panel title="Firmware" detail="Installed firmware and updates for your Time Stick.">
    <FactorySetupPanel controller={c} blocked={loading || waiting} />
    {device ? <View style={s.wrap}>
      <Metric label="Installed version" value={device.imageVersion} />
      <Metric label="Serial" value={device.serial} />
      <Metric label="Boot state" value={device.bootState} />
    </View> : null}
    <Text accessibilityLiveRegion="polite" style={s.body}>{c.error || message}</Text>
    {nativeTimeStick?.ethernetForwardingCheck ? <View style={{ gap: 8 }}>
      <Text style={s.strong}>Ethernet cable check</Text>
      <Text style={s.body}>Run in Ethernet mode with the Time Card Studio test peer listening on the other end of the cable. Checks packet delivery at 64, 512 and 1472 bytes. No clock or firmware settings change.</Text>
      <FormField label="Test peer IPv4" value={echoPeer} onChangeText={setEchoPeer} editable={!busy} autoCapitalize="none" autoCorrect={false} />
      <ActionButton label="Check Ethernet forwarding" kind="secondary" disabled={busy} onPress={() => void c.action(checkEthernet)} />
      {echoMessage ? <Text selectable accessibilityLiveRegion="polite" style={s.body}>{echoMessage}</Text> : null}
    </View> : null}
    <Choices label="Firmware releases" value={channel} disabled={busy}
      values={[{ value: 'stable', label: 'Stable' }, { value: 'beta', label: 'Include beta' }]}
      onChange={value => { setChannel(value as 'stable' | 'beta'); setRelease(null); setMessage('Check for updates to use the selected release channel.'); }} />
    <ActionButton label="Check for firmware updates" kind="secondary" disabled={busy || !idle || !nativeTimeStick?.midiFirmwareInfo}
      onPress={() => void c.action(check)} />
    <Text style={s.body}>Persistent updates remain installed after unplugging. Time Card Studio checks signed releases from ispcs.app against the device model and firmware version. Compatible signed releases can be installed without updating Time Card Studio. The device recovery version and each update are verified before installation.</Text>
    {c.transport === 'midi' ? <PersistentFirmwareUpdate controller={c} device={device} release={release} channel={channel}
      onVerified={async value => {
        setDevice(value); setRelease(null); setMessage(`Installed firmware ${value.imageVersion} (confirmed).`);
        try { await c.refreshFirmwareControls(); }
        catch (error) { setMessage(`Firmware ${value.imageVersion} is installed and confirmed. Refresh controls: ${timeStickErrorMessage(error)}`); }
      }} /> : null}
    <ActionButton label={showRAM ? 'Hide temporary firmware' : 'Temporary timing firmware'} kind="secondary" disabled={busy}
      onPress={() => setShowRAM(!showRAM)} />
    {showRAM ? <>
      <Text style={s.body}>Choose a verified timing package, then tap Load timing firmware. Time Card Studio identifies a connected bootstrap or waits up to five minutes for you to connect Time Stick, and loads automatically. Compatible Ethernet firmware switches to the loader without unplugging. Older Ethernet firmware needs one reconnect. Removing power discards the RAM image. This does not update flash.</Text>
      <ActionButton label="Use included timing firmware" kind="secondary"
        disabled={busy || loading || waiting || !cacheReady || !nativeTimeStick?.ramFirmwareInspect || !!c.status?.mayOwnActiveRun || !!c.status?.gnss?.mayOwnRX || !!c.status?.shutdownError}
        onPress={() => void c.action(selectIncluded)} />
      <Text style={s.body}>Includes Grandmaster and PI Follower, 1/2/4 exchanges per second, PPS and GNSS controls. A compatible signed bootstrap is required. Removing power restores the installed Ethernet firmware.</Text>
      {file?.summary.sha256 === INCLUDED_RAM_PAYLOAD_SHA256 ? <Text style={s.strong}>Included timing firmware selected</Text> : null}
      <View style={s.wrap}>
        <ActionButton label="Choose RAM package" kind="secondary" disabled={busy || !cacheReady || !nativeTimeStick?.ramFirmwareInspect} onPress={() => void c.action(selectFile)} />
        <ActionButton label="Find bootstrap" kind="secondary" disabled={busy} onPress={() => void c.action(scan)} />
      </View>
      {file ? <Text selectable style={s.body}>Version {file.hosted?.release.manifest.imageVersion ?? file.summary.version} · {file.summary.bytes.toLocaleString()} bytes{'\n'}{file.summary.mac ? `Time Stick ${file.summary.mac}` : 'Hardware identity is checked when loading.'}</Text> : null}
      {file?.summary.packageKind === 'signed' && (ramDevice ?? file.hosted?.device) ? <Text selectable style={s.body}>Prepared for {(ramDevice ?? file.hosted!.device).serial} · {(ramDevice ?? file.hosted!.device).mac}. Reconnecting another stick will not load this release.</Text> : null}
      {sources.length ? <Choices label="USB device" value={selected === null ? '' : String(selected)} disabled={busy}
        values={sources.map(source => ({ value: String(source.id), label: source.name || String(source.id) }))}
        onChange={value => { setSelected(Number(value)); setRAMRelease(null); setRAMDevice(null); setRAMMessage(''); }} /> : null}
      {nativeTimeStick?.ramFirmwareInfo ? <ActionButton label="Check temporary firmware updates" kind="secondary"
        disabled={busy || selected === null || !!c.status?.mayOwnActiveRun || !!c.status?.gnss?.mayOwnRX || !!c.status?.shutdownError} onPress={() => void c.action(checkRAM)} /> : null}
      {ramMessage ? <Text accessibilityLiveRegion="polite" style={s.body}>{ramMessage}</Text> : null}
      {savedHosted ? <ActionButton label="Restore saved release" kind="secondary" disabled={busy || !cacheReady} onPress={() => void c.action(restoreHosted)} /> : null}
      {cachePresent || file ? <ActionButton label="Clear saved RAM package" kind="secondary" disabled={busy || !cacheReady || loading || waiting} onPress={() => void c.action(clearSaved)} /> : null}
      {ramRelease ? <View style={s.divider}>
        <Text style={s.strong}>Timing firmware {ramRelease.manifest.imageVersion}</Text>
        <Text style={s.body}>{ramRelease.manifest.releaseNotes}</Text>
        <ActionButton label="Download temporary firmware" kind="secondary" disabled={busy || !cacheReady} onPress={() => void c.action(downloadRAM)} />
      </View> : null}
      {!file?.hosted ? <ActionButton label="Load for this connection" disabled={busy || !cacheReady || !file || selected === null || !!c.status?.mayOwnActiveRun || !!c.status?.gnss?.mayOwnRX || !!c.status?.shutdownError}
        onPress={() => void c.action(load)} /> : null}
      <ActionButton label="Load timing firmware" kind="secondary" disabled={busy || !cacheReady || !file || !nativeTimeStick?.ramFirmwareLoad || !!c.status?.mayOwnActiveRun || !!c.status?.gnss?.mayOwnRX || !!c.status?.shutdownError}
        onPress={() => void c.action(loadAfterReconnect)} />
      {waiting ? <ActionButton label="Cancel waiting" kind="secondary" onPress={() => { cancelledWait.current = true; }} /> : null}
      {loading ? <ActionButton label="Cancel loading" kind="danger" onPress={() => void nativeTimeStick?.ramFirmwareCancel?.()} /> : null}
      {lastLoad ? <View style={s.divider}>
        <Text style={s.strong}>Last RAM load</Text>
        <Text selectable style={s.body}>{lastLoad.started.wallTime}{'\n'}Version {lastLoad.image.version} · {lastLoad.image.mac || 'Identity checked during loading'}{'\n'}
          {lastLoad.activationAcknowledged === true ? 'Activation acknowledged. ' : lastLoad.state === 'in-progress' ? 'No final outcome was recorded. ' : 'Activation was not confirmed. '}
          {lastLoad.bootVerified === true ? 'Boot verified by the native result.' : 'Boot not verified.'}
          {lastLoad.enumerationAfter.length ? `\nUSB MIDI sources in last check: ${lastLoad.enumerationAfter.at(-1)!.sources.length}.` : ''}
          {lastLoad.error ? `\n${timeStickErrorMessage(lastLoad.error)}` : ''}</Text>
      </View> : null}
      {receiptWarning ? <Text accessibilityLiveRegion="polite" style={s.body}>{receiptWarning}</Text> : null}
      {progress ? <Text accessibilityLiveRegion="polite" style={s.body}>{progress.phase}: {progress.completedBytes.toLocaleString()} / {progress.totalBytes.toLocaleString()} bytes</Text> : null}
    </> : null}
  </Panel>;
}
