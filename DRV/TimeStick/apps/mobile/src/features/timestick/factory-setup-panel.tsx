import { isDesktop } from '@/utils/desktop';
import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState, View } from 'react-native';
import { useFocusEffect } from 'expo-router';
import { Text } from '@/components/text';
import { ActionButton } from '@/components/forms';
import { nativeTimeStick } from './native';
import { labStyles as s } from './components';
import { factorySetupAction, type FactorySetupProgress, type FactorySetupSnapshot } from './factory-setup';
import type { MIDITimingController } from './use-midi-timing';
import { timeStickErrorMessage } from './errors';

type FactorySetupPanelProps = { controller: MIDITimingController; blocked: boolean };

export function FactorySetupPanel(props: FactorySetupPanelProps) {
  // The connected firmware panel owns the live status and USB transport.
  // Unmount discovery and its old verification messages when MIDI/NCM connects.
  if (props.controller.status?.connected) return <View style={s.divider}>
    <Text style={s.strong}>Time Stick connected</Text>
    <Text style={s.body}>Use the installed firmware status and update controls below. First-time setup is only needed for a new stick.</Text>
  </View>;
  return <DisconnectedFactorySetupPanel {...props} />;
}

function DisconnectedFactorySetupPanel({ controller: c, blocked }: FactorySetupPanelProps) {
  const [snapshot, setSnapshot] = useState<FactorySetupSnapshot | null>(() =>
    nativeTimeStick?.v3HostCapabilities?.platform === 'iOS' ? { available: false, devices: [] } : null);
  const [progress, setProgress] = useState<FactorySetupProgress | null>(null);
  const [message, setMessage] = useState('');
  const [running, setRunning] = useState(false);
  const mounted = useRef(true), focused = useRef(false), scanning = useRef(false), installing = useRef(false);
  const disabled = c.busy || blocked || !!c.status?.commandBusy || running || !!progress?.busy;
  const blockedRef = useRef(disabled); blockedRef.current = disabled;
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  const scan = useCallback(async () => {
    if (!nativeTimeStick?.factorySetupDevices || scanning.current || installing.current || blockedRef.current || AppState.currentState !== 'active') return;
    scanning.current = true;
    try {
      const result = await nativeTimeStick.factorySetupDevices();
      if (mounted.current && focused.current) { setSnapshot(result); setMessage(''); }
    } catch (error) {
      if (mounted.current && focused.current) setMessage(timeStickErrorMessage(error));
    } finally { scanning.current = false; }
  }, []);
  useFocusEffect(useCallback(() => {
    focused.current = true; void scan();
    // Completed native reports describe an earlier check, possibly before an
    // upgrade or device swap. Restore active work only; Verify obtains new proof.
    void nativeTimeStick?.factorySetupStatus?.().then(value => {
      if (mounted.current && focused.current && value.busy) setProgress(value);
    }).catch(() => undefined);
    if (isDesktop()) return () => { focused.current = false; };
    const timer = setInterval(() => { void scan(); }, 5000);
    return () => { focused.current = false; clearInterval(timer); };
  }, [scan]));
  useEffect(() => {
    if (!running && !progress?.busy) return;
    let pending = false;
    const timer = setInterval(() => {
      if (pending || !nativeTimeStick?.factorySetupStatus) return;
      pending = true;
      void nativeTimeStick.factorySetupStatus().then(value => { if (mounted.current) setProgress(value); })
        .catch(() => undefined).finally(() => { pending = false; });
    }, 250);
    return () => clearInterval(timer);
  }, [running, progress?.busy]);
  async function install(id: string) {
    if (!nativeTimeStick?.factorySetupInstall || installing.current) return;
    installing.current = true; setRunning(true); setMessage(''); setProgress(null);
    try {
      const result = await nativeTimeStick.factorySetupInstall(id);
      if (mounted.current) setProgress(result);
    } finally {
      installing.current = false;
      if (mounted.current) {
        setRunning(false);
        const result = await nativeTimeStick.factorySetupStatus?.();
        if (mounted.current && result) setProgress(result);
      }
    }
  }
  if (!nativeTimeStick?.factorySetupDevices) return null;
  return <View style={s.divider}>
    <Text style={s.strong}>First-time Time Stick setup</Text>
    {snapshot?.available === false ? <Text style={s.body}>{snapshot.reason ?? 'Set up a new Time Stick once with Time Card Studio on a Mac, then connect it here.'}</Text> : <>
      <Text style={s.body}>Connect a fresh Time Stick v3 directly to this computer. Time Card Studio saves its original firmware and installs recovery 71 and the included timing firmware, preserving its MAC address and serial number. Keep it connected until prompted to unplug it.</Text>
      {snapshot?.devices.map(device => {
        const action = factorySetupAction(device);
        return <View key={device.id} style={{ gap: 8 }}>
          <Text style={s.strong}>Time Stick {device.serial}</Text>
          <Text selectable style={s.body}>{device.mac ? device.mac + ' · ' : ''}{device.detail ? device.detail + ' ' : ''}{device.detail && device.state === 'unsupported' ? '' : progress?.needsReconnect && progress.serial === device.serial && device.state !== 'installed' ? 'Installation verified; reconnect to finish' : device.state === 'needs-identification' ? 'Ethernet mode; firmware checked before installation' : device.state === 'factory' ? 'Ready for first-time setup' : device.state === 'installed' ? 'Timing firmware detected. Choose Verify to check it. To upgrade, connect under Device and open Firmware.' : 'This firmware needs a different recovery procedure'}</Text>
          {action ? <ActionButton label={action} disabled={disabled} onPress={() => void c.action(() => install(device.id))} /> : null}
        </View>;
      })}
      {snapshot?.devices.length === 0 && !running ? <Text style={s.body}>No Time Stick detected. Connect it directly to this computer.</Text> : null}
      <ActionButton label="Refresh connected sticks" kind="secondary" disabled={disabled} onPress={() => void scan()} />
    </>}
    {message ? <Text accessibilityLiveRegion="polite" style={s.body}>{message}</Text> : null}
    {progress?.message ? <Text accessibilityLiveRegion="polite" style={s.body}>{progress.message}{progress.busy ? ` (${progress.progress}%)` : ''}</Text> : null}
    {progress?.backupSaved ? <Text style={s.body}>The original firmware backup is saved privately on this computer.</Text> : null}
  </View>;
}
