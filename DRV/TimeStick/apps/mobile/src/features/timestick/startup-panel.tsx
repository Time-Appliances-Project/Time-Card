import { useEffect, useRef, useState } from 'react';
import { FirmwareApproval } from './firmware-approval';
import { AppState, View } from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { ActionButton } from '@/components/forms';
import { Text } from '@/components/text';
import { labStyles as s } from './components';
import { nativeTimeStick } from './native';
import { nativeFirmwareTrust } from './firmware-crypto';
import { nativeFirmwareReleaseService } from './firmware-service';
import { cacheFirmwarePackage, readCachedFirmwarePackage } from './firmware-cache';
import { firmwareBase64 } from './firmware-catalog';
import { firmwareContainer } from './firmware-package';
import type { FirmwareDevice } from './firmware-update';
import type { MIDITimingController } from './use-midi-timing';
import { matchesStartup, originalRecovery, readStartup, startupSession, startupTiming,
  type StartupRecord, type StartupStage } from './startup-upgrade';

const key = 'timestick.ethernet-startup.v1';
const cache = key + '.signed';
const instructions: Record<StartupStage, string> = {
  entering: 'Wait for the same stick to appear in recovery. Install startup only with a stable power supply and a recovery programmer available.',
  writing: 'Do not unplug or repeat the installation. Check the readback receipt. If the operation stopped, inspect its report before any further changes.',
  written: 'Flash readback passed. Remove USB power for 15 seconds and reconnect this stick. It will start in recovery. Restart the confirmed timing firmware below.',
  resuming: 'The restart was requested. Check the running timing image before continuing.',
  ethernet: 'Remove USB power for 15 seconds and reconnect. Let Ethernet start without selecting Timing. Once USB Ethernet has a link-local address, verify the switch to MIDI.',
  switching: 'The Ethernet switch was requested. Check the returned MIDI identity. If it stayed in Ethernet, check the Ethernet connection again.',
  complete: 'Ethernet startup and the return to confirmed MIDI timing were verified.',
  cancelled: 'Startup installation cancelled. Reconnect to check the installed timing image.',
};

export function StartupPanel({ controller, device, beta, appVersion, disabled, onVerified, onPending }: {
  controller: MIDITimingController; device: FirmwareDevice | null; beta: boolean; appVersion: string; disabled: boolean;
  onVerified: (d: FirmwareDevice) => Promise<void>; onPending: (pending: boolean) => void;
}) {
  const [record, setRecord] = useState<StartupRecord | null>(null);
  const [message, setMessage] = useState('');
  const [ready, setReady] = useState(false);
  const mounted = useRef(false);
  const active = () => mounted.current && AppState.currentState === 'active';
  function update(r: StartupRecord | null) {
    setRecord(r);
    onPending(!!r && r.stage !== 'cancelled' && r.stage !== 'complete');
  }
  useEffect(() => {
    mounted.current = true;
    void AsyncStorage.getItem(key).then(text => {
      if (mounted.current) { update(readStartup(text)); setReady(true); }
    }).catch(e => { if (mounted.current) setMessage(String(e)); });
    return () => { mounted.current = false; };
  }, [onPending]);
  const pending = record && !['complete', 'cancelled'].includes(record.stage) ? record : null;
  const eligible = beta && device && matchesStartup(device, device, originalRecovery);
  const same = record && device && record.serial === device.serial && record.mac === device.mac;
  if (!nativeTimeStick?.startupSetup || (!pending && !eligible && !message && !same)) return null;
  const save = async (r: StartupRecord) => {
    await AsyncStorage.setItem(key, JSON.stringify(r));
    if (mounted.current) { setMessage(''); update(r); }
  };
  async function run(action: 'begin' | 'install' | 'receipt' | 'resume' | 'cancel' | 'check' | 'verify' | 'midi') {
    if (!nativeTimeStick || !active()) return;
    setMessage('');
    const target = pending ?? device;
    if (!target) throw new Error('Check the selected Time Stick again.');
    if (action === 'begin') {
      if (!device || !eligible || pending) throw new Error('Check the confirmed beta timing release first.');
      setMessage('Checking publication and the startup companion...');
      const service = await nativeFirmwareReleaseService({ appVersion, channel: 'beta' });
      // Look up the same signed artifact, even after its slot has been confirmed.
      const baseline = { ...device, releaseCounter: 71 };
      const match = (await service.check(baseline)).available.find(r => r.packageSHA256 === startupTiming);
      if (!match) throw new Error('The paired beta release is unavailable. Startup is unchanged.');
      const pkg = await service.download(match, baseline);
      await AsyncStorage.setItem(cache, cacheFirmwarePackage(pkg, startupTiming));
    }
    const pkg = await readCachedFirmwarePackage(await AsyncStorage.getItem(cache) ?? '', startupTiming, await nativeFirmwareTrust());
    const attempt = pending?.attempt ?? (await nativeTimeStick.firmwareTransferID!()).toLowerCase().replaceAll('-', '');
    const session = startupSession(nativeTimeStick, { ...target, attempt }, firmwareBase64(firmwareContainer(pkg)), active, save, setMessage);
    switch (action) {
      case 'begin': return session.enter();
      case 'install': return session.install();
      case 'receipt': return session.recoverReceipt();
      case 'resume': return session.resume(false);
      case 'cancel': return session.resume(true);
      case 'check': await session.checkRunning(record?.stage === 'entering'); return;
      case 'verify': case 'midi': await onVerified(await session.verify(action === 'midi')); return;
    }
  }
  function button(label: string, task: Parameters<typeof run>[0], warning?: string) {
    const start = () => void controller.action(() => run(task), setMessage);
    if (warning) return <FirmwareApproval key={task + (pending?.serial ?? device?.serial) + (pending?.mac ?? device?.mac)}
      label={label} warning={warning} disabled={disabled || !ready} onApprove={start} />;
    return <ActionButton label={label} kind="secondary" disabled={disabled || !ready} onPress={start} />;
  }
  return <View style={s.divider}>
    <Text style={s.strong}>Ethernet startup · {pending?.serial ?? device?.serial}</Text>
    {record && (pending || record.serial === device?.serial) ? <Text style={s.body}>{instructions[record.stage]}</Text> : null}
    {!pending && eligible ? <>
      <Text style={s.body}>Optional beta. The timing update leaves startup unchanged. This separate installation starts in USB Ethernet and lets Time Card Studio select MIDI timing.</Text>
      {button('Prepare Ethernet startup', 'begin', 'Time Card Studio will verify the downloads and restart this stick in recovery. The next step changes its boot firmware.')}
    </> : null}
    {pending?.stage === 'entering' ? <>
      {button('Install Ethernet startup', 'install', 'This replaces the primary boot header. Power loss could require an external flash programmer. Keep the stick connected and Time Card Studio open until readback completes.')}
      {button('Cancel and restart original timing', 'cancel')}
      {button('Check if timing is still running', 'check')}
    </> : null}
    {pending?.stage === 'writing' ? button('Check installation receipt', 'receipt') : null}
    {pending?.stage === 'written' ? button('Restart confirmed timing', 'resume') : null}
    {pending?.stage === 'resuming' ? <>
      {button('Check running timing firmware', 'check')}
      {button('Restart if still in verified recovery', 'resume')}
    </> : null}
    {pending?.stage === 'ethernet' || pending?.stage === 'switching' ? button('Verify Ethernet and switch to MIDI', 'verify') : null}
    {pending?.stage === 'switching' ? button('Verify returned MIDI device', 'midi') : null}
    {message ? <Text style={s.body} selectable accessibilityLiveRegion="polite">{message}</Text> : null}
  </View>;
}
