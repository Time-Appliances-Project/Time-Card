import { useEffect, useRef, useState } from 'react';
import { FirmwareApproval } from './firmware-approval';
import { AppState, View } from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import * as Application from 'expo-application';
import Constants from 'expo-constants';
import { Text } from '@/components/text';
import { ActionButton } from '@/components/forms';
import { labStyles as s } from './components';
import { nativeTimeStick, type FirmwareRecoveryTarget } from './native';
import { nativeFirmwareReleaseService } from './firmware-service';
import { nativeFirmwareTrust } from './firmware-crypto';
import { cacheFirmwarePackage, readCachedFirmwarePackage } from './firmware-cache';
import { firmwareWireTransport } from './firmware-wire';
import { FirmwareInstaller, parseFirmwareInstallRecord, type FirmwareInstallRecord, type FirmwareInstallProgress } from './firmware-install';
import type { VerifiedFirmwareRelease } from './firmware-catalog';
import { firmwareContainer, type VerifiedFirmwarePackage } from './firmware-package';
import { firmwareBase64 } from '../../../../../packages/timestick-firmware/catalog';
import type { FirmwareDevice } from './firmware-update';
import type { MIDITimingController } from './use-midi-timing';

import { StartupPanel } from './startup-panel';
import { ethernetBaseline, startupTiming } from './startup-upgrade';
import { includedUpdateHash, includedRecovery, canStartIncluded, loadIncludedUpdate } from './included-update';

const storageKey = 'timestick.firmware-install.v1';
const cacheKey = 'timestick.firmware-package.v1';
const recoveryQualified = (d: FirmwareDevice, hashes: readonly string[]) =>
  d.recoveryIdentityScope === 'resident-chain-v1' && hashes.includes(d.recoveryImageSHA256);
const unfinished = (r: FirmwareInstallRecord | null) => !!r && !['complete', 'aborted'].includes(r.stage);

export function PersistentFirmwareUpdate({ controller: c, device, release, channel, onVerified }: {
  channel: 'stable' | 'beta'; controller: MIDITimingController; device: FirmwareDevice | null; release: VerifiedFirmwareRelease | null; onVerified: (device: FirmwareDevice) => Promise<void>;
}) {
  const [saved, setSaved] = useState<FirmwareInstallRecord | null>(null);
  const [startupPending, setStartupPending] = useState(!!nativeTimeStick?.startupSetup);
  const [ready, setReady] = useState(false);
  const [qualified, setQualified] = useState<string[]>([]);
  const [benchTarget, setBenchTarget] = useState<FirmwareRecoveryTarget | null>(null);
  const [download, setDownload] = useState<{ pkg: VerifiedFirmwarePackage; release: VerifiedFirmwareRelease; mac: string } | null>(null);
  const [progress, setProgress] = useState<FirmwareInstallProgress | null>(null);
  const [message, setMessage] = useState('');
  const [sources, setSources] = useState<{ id: number; name: string }[]>([]);
  const mounted = useRef(true), installer = useRef<FirmwareInstaller | null>(null);
  const options = { appVersion: Application.nativeApplicationVersion ?? Constants.expoConfig?.version ?? '0.0.0', channel };
  const busy = c.busy || !!c.status?.commandBusy;
  // Firmware recovery uses its own USB MIDI channel. A disconnected PTP
  // controller is idle for this gate; the native updater still verifies the
  // device's timingIdle and cleanupConfirmed flags before any flash command.
  const idle = !c.status?.connected || (!c.status.mayOwnActiveRun && !c.status.gnss?.mayOwnRX && !c.status.shutdownError);
  const signedAvailable = (d: FirmwareDevice) => !!nativeTimeStick?.prepareSignedFirmwareUpdate && !!nativeTimeStick?.signedFirmwareExchange &&
    d.model === 'TimeStick3' && d.chip === 'AX88279A' && d.hardwareRevision === 'V3' && d.imageABI === 'tstk-rv32-app-v2' &&
    d.recoveryIdentityScope === 'resident-chain-v1' && (d.recoveryImageSHA256 === includedRecovery || ethernetBaseline(d) ||
      (benchTarget?.serial === d.serial && benchTarget.mac === d.mac && benchTarget.recoveryImageSHA256 === d.recoveryImageSHA256));
  useEffect(() => {
    mounted.current = true;
    const target = nativeTimeStick?.signedFirmwareBenchTarget?.().catch(() => null) ?? null;
    void Promise.all([AsyncStorage.getItem(storageKey), nativeTimeStick?.firmwareRecoveryImages?.() ?? [], target]).then(([text, hashes, bench]) => {
      const record = text ? parseFirmwareInstallRecord(text) : null;
      if (mounted.current) { setSaved(record); setQualified(hashes); setBenchTarget(bench); setReady(true); }
    }).catch(error => { if (mounted.current) setMessage(`Could not read update recovery state: ${String(error)}`); });
    const subscription = AppState.addEventListener('change', state => { if (state !== 'active') installer.current?.pause(); });
    return () => { mounted.current = false; installer.current?.pause(); subscription.remove(); };
  }, []);
  async function query() {
    if (!nativeTimeStick?.midiFirmwareInfo) throw new Error('Firmware discovery is unavailable.');
    const info = await nativeTimeStick.midiFirmwareInfo();
    if (info.status !== 'available') throw new Error(info.reason);
    return info.device;
  }
  async function holdRecovery() {
    if (!nativeTimeStick?.midiFirmwareExchange || !nativeTimeStick.firmwareTransferID) throw new Error('Recovery control is unavailable.');
    const latest = await query();
    if (!device || latest.serial !== device.serial || latest.mac !== device.mac) throw new Error('The connected Time Stick changed. Check firmware status again.');
    const port = firmwareWireTransport(nativeTimeStick.midiFirmwareExchange.bind(nativeTimeStick), latest);
    await port.holdRecovery(1, await nativeTimeStick.firmwareTransferID());
    if (mounted.current) setMessage('Time Stick will stay in recovery until you restart installed firmware, activate an update, or remove USB power. No flash was changed.');
  }
  async function resumeConfirmed() {
    if (unfinished(saved)) throw new Error('Finish or cancel the saved update before restarting firmware.');
    if (!nativeTimeStick?.midiFirmwareExchange || !nativeTimeStick.firmwareTransferID) throw new Error('Recovery control is unavailable.');
    const latest = await query();
    if (!device || latest.serial !== device.serial || latest.mac !== device.mac || !recoveryQualified(latest, qualified)) {
      throw new Error('Check the connected Time Stick and its recovery firmware again.');
    }
    const transfer = await nativeTimeStick.firmwareTransferID();
    const intent = { serial: latest.serial, mac: latest.mac, transfer, request: 1, state: 'submitted', at: Date.now() };
    await AsyncStorage.setItem('timestick.firmware-resume.v1', JSON.stringify(intent));
    await firmwareWireTransport(nativeTimeStick.midiFirmwareExchange.bind(nativeTimeStick), latest).resumeConfirmed(1, transfer);
    await AsyncStorage.setItem('timestick.firmware-resume.v1', JSON.stringify({ ...intent, state: 'acknowledged' }));
    if (mounted.current) setMessage('Restart acknowledged. Reconnect Time Stick to use its verified installed firmware.');
  }
  async function prepareDownload() {
    if (!release) return;
    const latest = await query(), service = await nativeFirmwareReleaseService(options);
    const pkg = await service.download(release, latest);
    await AsyncStorage.setItem(cacheKey, cacheFirmwarePackage(pkg, release.packageSHA256));
    if (mounted.current) {
      setDownload({ pkg, release, mac: latest.mac });
      setMessage(`Version ${pkg.manifest.imageVersion} downloaded and verified. ${(signedAvailable(latest) || recoveryQualified(latest, qualified)) ? 'Ready to install.' : 'This device still needs a qualified recovery updater before installation.'}`);
    }
  }
  async function run(action: 'start' | 'continue' | 'abort', useIncluded = false, checkpoint?: FirmwareInstallRecord): Promise<void> {
    if (!ready || !nativeTimeStick?.midiFirmwareExchange || !nativeTimeStick.firmwareTransferID) throw new Error('Firmware installation is unavailable.');
    const latest = await query();
    const pending = action === 'start' ? undefined : checkpoint ?? saved ?? undefined;
    const bundled = pending ? pending.packageSHA256 === includedUpdateHash : useIncluded;
    const sameDevice = device?.mac === latest.mac && device.serial === latest.serial;
    if (action === 'start' && !sameDevice) throw new Error('The selected stick changed. Check firmware status again.');
    if (bundled ? !nativeTimeStick.includedFirmwareExchange || (action === 'start' && !canStartIncluded(latest)) :
        !(signedAvailable(latest) || recoveryQualified(latest, qualified))) throw new Error('This update is unavailable for the connected device and recovery image.');
    // Resume the channel that was explicitly approved for this signed package,
    // including after the app restarts with the default stable filter.
    let installOptions = options;
    if (!bundled && pending) {
      const cached = await AsyncStorage.getItem(cacheKey);
      if (!cached) throw new Error('The verified update package is missing. Keep the stick connected and download it again.');
      const pkg = await readCachedFirmwarePackage(cached, pending.packageSHA256, await nativeFirmwareTrust());
      installOptions = { ...options, channel: pkg.manifest.channel };
    }
    const service = bundled ? null : await nativeFirmwareReleaseService(installOptions);
    if (action === 'start' && unfinished(saved)) throw new Error('Finish or resolve the saved update first.');
    if (action !== 'start' && !pending) throw new Error('No saved update is available.');
    // Query the catalog from the previous confirmed counter during trial/rescue.
    // This still checks the current publication and signing policy before continuing.
    const catalogDevice = { ...latest, releaseCounter: pending?.checkpoint.previousReleaseCounter ?? latest.releaseCounter };
    let selected = download?.mac === latest.mac ? download : null;
    if (bundled) {
      const pkg = await loadIncludedUpdate();
      selected = { pkg, mac: latest.mac, release: { manifest: pkg.manifest, packageSHA256: includedUpdateHash,
        packageBytes: pkg.fileBytes, downloadURL: '', publishedAt: '' } };
    } else if (pending && action === 'abort') {
      const cached = await AsyncStorage.getItem(cacheKey);
      if (!cached) throw new Error('The signed recovery package is unavailable. Contact support before changing the device.');
      const pkg = await readCachedFirmwarePackage(cached, pending.packageSHA256, await nativeFirmwareTrust());
      // Cancellation uses the authenticated package identity but does not require a withdrawn
      // release to become published again. It cannot write or activate the new image.
      selected = { pkg, mac: latest.mac, release: { manifest: pkg.manifest, packageSHA256: pending.packageSHA256,
        packageBytes: pkg.fileBytes, downloadURL: '', publishedAt: '' } };
    } else if (pending) {
      const found = await service!.check(catalogDevice);
      const target = found.available.find(item => item.packageSHA256 === pending.packageSHA256);
      if (!target) throw new Error('The saved firmware release is no longer published. Keep the device in recovery and contact support.');
      selected = { pkg: await service!.download(target, catalogDevice), release: target, mac: latest.mac };
      await AsyncStorage.setItem(cacheKey, cacheFirmwarePackage(selected.pkg, target.packageSHA256));
    }
    if (!selected) throw new Error('Download and verify the selected release first.');
    const chosen = selected;
    if (action === 'start') await AsyncStorage.setItem(cacheKey, cacheFirmwarePackage(chosen.pkg, chosen.release.packageSHA256));
    const transactionID = pending?.checkpoint.transferId ?? await nativeTimeStick.firmwareTransferID();
    const authorization = !bundled && signedAvailable(latest) ? await nativeTimeStick.prepareSignedFirmwareUpdate!(
      latest.serial, latest.mac, transactionID, firmwareBase64(firmwareContainer(chosen.pkg))) : null;
    if (authorization && (authorization.serial !== latest.serial || authorization.mac !== latest.mac ||
        authorization.packageSHA256 !== chosen.release.packageSHA256 || authorization.recoveryImageSHA256 !== latest.recoveryImageSHA256)) {
      throw new Error('Native update verification did not match the selected package and device.');
    }
    const exchange = bundled ? async (op: number, request: number, transfer: string, body: string) => {
      if (op === 0x12) await query(); // The manifest upload can outlive the freshness window.
      return nativeTimeStick!.includedFirmwareExchange!(latest.serial, latest.mac, op, request, transfer, body);
    } : authorization ? async (op: number, request: number, transfer: string, body: string) => {
      if (op === 0x12) await query();
      return nativeTimeStick!.signedFirmwareExchange!(authorization.token, op, request, transfer, body);
    } : nativeTimeStick.midiFirmwareExchange.bind(nativeTimeStick);
    const transaction = new FirmwareInstaller(chosen.pkg, latest, chosen.release.packageSHA256, transactionID, {
        query, port: firmwareWireTransport(exchange, latest),
        policy: { ...installOptions, channel: bundled ? 'beta' : installOptions.channel, qualifiedRecoveryImages: new Set(bundled ? [includedRecovery] : authorization ? [authorization.recoveryImageSHA256] : qualified) },
        recheckPublication: current => bundled ? loadIncludedUpdate() : service!.recheck(chosen.release, { ...current, releaseCounter: catalogDevice.releaseCounter }),
        active: () => mounted.current && AppState.currentState === 'active', now: Date.now,
        save: async record => { await AsyncStorage.setItem(storageKey, JSON.stringify(record)); if (mounted.current) setSaved(record); },
        progress: value => { if (mounted.current) setProgress(value); },
      }, pending);
    installer.current = transaction;
    try {
      const result = action === 'start' ? await transaction.start() : action === 'abort' ? (await transaction.abort(), 'aborted') : await transaction.continue();
      if ((bundled || authorization) && (result === 'reconnect-recovery' || result === 'reconnect-trial')) {
        const recovery = result === 'reconnect-recovery';
        setMessage(recovery ? 'Waiting for this stick to enter recovery...' : `Waiting for firmware ${chosen.pkg.manifest.imageVersion} to boot...`);
        const end = Date.now() + 30000;
        while (mounted.current && AppState.currentState === 'active' && Date.now() < end) {
          await new Promise(resolve => setTimeout(resolve, 300));
          const matches = (await nativeTimeStick.midiSources?.() ?? []).filter(s => s.serial === latest.serial);
          if (matches.length > 1) throw new Error('Multiple MIDI sources have the selected serial number. Reconnect only the selected stick.');
          if (!matches.length) continue;
          let current: FirmwareDevice;
          try { await nativeTimeStick.midiConnect!(matches[0].id); current = await query(); } catch { continue; }
          if (current.mac !== latest.mac || current.serial !== latest.serial) throw new Error('The reconnected stick has a different identity.');
          if (current.bootState !== (recovery ? 'rescue' : 'trial')) continue;
          if (recovery) {
            const held = await firmwareWireTransport(exchange, current, authorization ?? undefined)
              .holdRecovery(1, transactionID);
            if (held.confirmedImageSHA256 !== latest.confirmedImageSHA256 || held.confirmedReleaseCounter !== latest.confirmedReleaseCounter)
              throw new Error('Recovery reported a different confirmed image.');
          }
          const record = await AsyncStorage.getItem(storageKey);
          if (!record) throw new Error('The saved update record is missing.');
          return await run('continue', bundled, parseFirmwareInstallRecord(record));
        }
      }
      if (result === 'complete') {
        const verified = await query(), m = chosen.pkg.manifest;
        if (verified.serial !== latest.serial || verified.mac !== latest.mac || verified.bootState !== 'confirmed' ||
            verified.imageVersion !== m.imageVersion || verified.imageSHA256 !== m.payloadSHA256 ||
            verified.confirmedImageSHA256 !== m.payloadSHA256 || verified.confirmedReleaseCounter !== m.releaseCounter) {
          throw new Error('Check firmware status again. The running and confirmed images could not both be verified.');
        }
        if (mounted.current) await onVerified(verified);
      }
      if (mounted.current) setMessage(result === 'reconnect-recovery' ? 'Recovery restart acknowledged. Reconnect the updater below, then continue the saved update.' :
        result === 'reconnect-trial' ? 'Image verified and activation acknowledged. Reconnect the updater, then verify and confirm the new running firmware.' :
        result === 'complete' && chosen.release.packageSHA256 === startupTiming ? 'Timing firmware 80.4 confirmed. Ethernet startup requires a separate installation.' :
        result === 'complete' ? 'Firmware update complete. The running image and version were verified and confirmed.' : 'Update canceled. The previous confirmed firmware is retained.');
    } finally { installer.current = null; }
  }
  function confirmInstall(bundled: boolean) {
    if (!device || (!bundled && (!download || download.mac !== device.mac || download.release.packageSHA256 !== release?.packageSHA256))) return null;
    const version = bundled ? '75 beta' : download!.pkg.manifest.imageVersion;
    return <FirmwareApproval key={device.serial + device.mac + (bundled ? includedUpdateHash : download!.release.packageSHA256)}
      label={bundled ? 'Install included firmware 75 beta' : 'Install firmware update'}
      disabled={busy || !ready || !idle || (!bundled && !(signedAvailable(device) || recoveryQualified(device, qualified)))}
      warning={'Install ' + version + ' on ' + device.serial + '? This update remains installed after unplugging. Keep the stick connected and Time Card Studio open.'}
      onApprove={() => void c.action(() => run('start', bundled))} />;
  }
  return <View style={s.divider}>
    {nativeTimeStick?.startupSetup ? <StartupPanel controller={c} device={device} beta={channel === 'beta'}
      appVersion={options.appVersion} disabled={busy || !idle || !ready || unfinished(saved)} onVerified={onVerified} onPending={setStartupPending} /> : null}
    {!startupPending && device && nativeTimeStick?.includedFirmwareExchange && canStartIncluded(device) && !unfinished(saved) ?
      confirmInstall(true) : null}
    {!startupPending && device?.recoveryBootHold === true ? <>
      <Text style={s.body}>Keep the recovery loader open while preparing an update.</Text>
      <ActionButton label="Stay in recovery" kind="secondary" disabled={busy || !idle} onPress={() => void c.action(holdRecovery)} />
    </> : null}
    {!startupPending && device?.bootState === 'rescue' && device.protectedRecovery && recoveryQualified(device, qualified) && !unfinished(saved) ?
      <ActionButton label="Restart installed firmware" kind="secondary" disabled={busy || !idle || !ready} onPress={() => void c.action(resumeConfirmed)} /> : null}
    {!startupPending && release && !unfinished(saved) ? <>
      <Text style={s.strong}>Version {release.manifest.imageVersion}</Text>
      <Text style={s.body}>{release.manifest.releaseNotes}</Text>
      {release.packageSHA256 === startupTiming && !nativeTimeStick?.startupSetup ?
        <Text style={s.body}>This installs timing only. Use the desktop startup installer to change the default USB mode.</Text> : null}
      <ActionButton label="Download and verify update" kind="secondary" disabled={busy || !idle || !ready} onPress={() => void c.action(prepareDownload)} />
      {confirmInstall(false)}
    </> : null}
    {unfinished(saved) ? <>
      <Text style={s.strong}>Saved firmware update</Text>
      <Text style={s.body}>Progress is saved before each device command. Reconnect the same Time Stick to check its actual state before continuing.</Text>
      <ActionButton label="Continue saved update" disabled={busy || !idle || !ready} onPress={() => void c.action(() => run('continue'))} />
      <ActionButton label="Cancel staged update" kind="secondary" disabled={busy || !idle || saved?.stage !== 'transfer'} onPress={() => void c.action(() => run('abort'))} />
    </> : null}
    {unfinished(saved) || device?.bootState === 'rescue' || device?.bootState === 'trial' ? <>
      <ActionButton label="Find updater after restart" kind="secondary" disabled={busy} onPress={() => void c.action(async () => {
        const found = await nativeTimeStick?.midiSources?.() ?? [];
        if (mounted.current) { setSources(found); setMessage(found.length ? 'Select the Time Stick updater. Its identity is checked again before continuing.' : 'No USB updater found. Keep Time Stick connected and check again.'); }
      })} />
      {sources.map(source => <ActionButton key={source.id} label={`Connect ${source.name || 'Time Stick'}`} kind="secondary" disabled={busy} onPress={() => void c.action(async () => {
        await nativeTimeStick?.midiConnect?.(source.id);
        const info = await query();
        if (mounted.current) { setSources([]); setMessage(`Connected ${info.serial}, firmware ${info.imageVersion}, ${info.bootState}. Continue the saved update to reconcile progress.`); }
      })} />)}
    </> : null}
    {message ? <Text accessibilityLiveRegion="polite" style={s.body}>{message}</Text> : null}
    {progress ? <Text accessibilityLiveRegion="polite" style={s.body}>{progress.phase}: {progress.committedBytes.toLocaleString()} / {progress.totalBytes.toLocaleString()} bytes acknowledged</Text> : null}
  </View>;
}
