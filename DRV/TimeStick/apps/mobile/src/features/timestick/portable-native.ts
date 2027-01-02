import type { EthernetAdapter, EthernetPeerStatus, FirmwareRecoveryTarget, NativeTimeStick } from './native';
import Constants from 'expo-constants';
import { NativePort, type NativeInvoke } from '../../../../../packages/timestick-client/port';
import { TimeStickClient } from '../../../../../packages/timestick-client/client';
import { portableRAMReleaseTrust, ramReleaseKeys } from '../../../../../packages/timestick-client/ram-release-trust';
import { unbase64 } from '../../../../../packages/timestick-client/port';
import { verifyWindowsFactoryBoot } from './windows-factory';
import { AndroidClockSession } from './android-clock-session';


export function portableTimeStick(invoke: NativeInvoke, platform: 'android' | 'windows' | 'linux' = 'windows'): NativeTimeStick {
  const port = new NativePort(invoke), ramTrust = portableRAMReleaseTrust(port), client = new TimeStickClient(port, undefined, { trust: ramTrust, appVersion: Constants.expoConfig?.version ?? '0.0.0', persistServo: true, sharedIO: true, automaticRole: platform !== 'android' });
  const bridge = new AndroidClockSession(client, port, platform);
  const disconnect = async () => { await bridge.stop(); if (platform === 'android') await port.call('cancelOpen'); await client.disconnect(); };
  const unavailable = async (): Promise<never> => { throw new Error('This engineering transport is unavailable on this platform. Use Direct USB timing.'); };
  const ethernetAdapters = () => port.call<EthernetAdapter[]>('ethernetAdapters');
  let bootReceipt: import('./factory-setup').FactorySetupProgress | undefined;
  const requestFlashPermission = async () => { throw Error('Flash unavailable on desktop.'); };
  const controls: Partial<NativeTimeStick> = {
    ...(platform === 'linux' ? {
      includedFirmwarePackage: () => port.call<string>('includedFirmwarePackage'),
      verifyIncludedFirmwareSignature: (message: string, signature: string) => port.call<boolean>('verifyIncludedFirmwareSignature', { message, signature }),
      includedFirmwareExchange: (serial: string, mac: string, op: number, request: number, transfer: string, body: string) => {
        bridge.requireIdle(); return client.includedFirmwareExchange(serial, mac, op, request, transfer, body);
      },
    } : {}),
    ...(platform === 'windows' ? {
      ethernetAdapters, ethernetPeerStart: (id: string, role: 'follower' | 'grandmaster') => client.startEthernetPeer(id, role),
      ethernetPeerStatus: () => port.call<EthernetPeerStatus>('ethernetPeerStatus'),
      ethernetPeerStop: () => port.call<EthernetPeerStatus>('ethernetPeerStop'),
    } : {}),
    midiDomain: domain => { bridge.requireIdle(); return client.domain(domain); },
    midiRate: hz => { bridge.requireIdle(); return client.rate(hz); }, midiSelectRole: role => { bridge.requireIdle(); return client.selectRole(role); }, midiConfigureServo: config => { bridge.requireIdle(); return client.configureServo(config); },
    clockBridgeStatus: () => bridge.status(), clockBridgeStart: direction => bridge.start(direction), clockBridgeStop: () => bridge.stop(),
    clockPulseStop: () => bridge.stopPulses(), clockPulseStart: options => bridge.startPulses(options),
    ...(platform === 'android' ? {
      clockRequestFlashPermission: async () => {
        await requestFlashPermission();
        await port.call<void>('pulseCheckFlashlight');
      },
    } : {}),
    ...(platform !== 'android' ? {
      startupSetup: async (serial: string, mac: string, action: 'check' | 'install' | 'receipt', attempt: string) => {
        bridge.requireIdle();
        if (action === 'install' && client.status().connected) throw new Error('Disconnect MIDI before startup installation.');
        bootReceipt = undefined;
        const command = { check: 'startup-check', install: 'startup', receipt: 'startup-receipt' }[action];
        const id = [command, serial, mac.replaceAll(':', ''), attempt].join(':');
        return port.call<import('./factory-setup').FactorySetupProgress>('factoryInstall', { id });
      },
      factorySetupDevices: () => port.call<import('./factory-setup').FactorySetupSnapshot>('factoryDevices'),
      factorySetupStatus: async () => bootReceipt ?? await port.call<import('./factory-setup').FactorySetupProgress>('factoryStatus'),
      factorySetupInstall: async (id: string) => { bridge.requireIdle(); bootReceipt = undefined; if (id.startsWith('verify:')) return bootReceipt = await verifyWindowsFactoryBoot(client,id); return port.call<import('./factory-setup').FactorySetupProgress>('factoryInstall', { id }); },
    } : { factorySetupDevices: async () => ({ available: false, devices: [], reason: 'Prepare a new Time Stick once with Time Card Studio on Mac, then connect it here.' }) }),
  };
  return {
    ...controls,
    ethernetFirstTargets: () => port.call('ethernetFirstTargets'),
    ethernetFirstReset: target => { bridge.requireIdle(); if (client.status().connected) throw new Error('Disconnect the current Time Stick first.'); return port.call('ethernetFirstReset', target); },
    midiSelectBootTiming: (mac, serial) => { bridge.requireIdle(); return client.selectBootTiming(mac, serial); },
    clockPulsePreview: async options => {
      bridge.requireIdle();
      if (options.flashlight) await requestFlashPermission();
      bridge.requireIdle();
      await port.call<void>('pulsePreview', { ...options });
    },
    midiSources: () => client.sources(), midiConnect: id => { bridge.requireIdle(); return client.connect(id); }, midiDisconnect: disconnect,
    midiStatus: async () => client.status(), midiCommand: async op => { if (op === 3) await bridge.stop(); else bridge.requireIdle(); return client.command(op); }, midiGNSSCommand: options => { bridge.requireIdle(); return client.gnssCommand(options); },
    midiExportRun: async () => client.exportRun(), midiSavedRuns: () => client.savedRuns(), midiReadRun: id => client.readRun(id),
    midiFirmwareInfo: () => client.firmwareInfo(), midiFirmwareExchange: (op, req, owner, body) => client.firmwareExchange(op, req, owner, body),
    firmwareTransferID: () => port.call<string>('uuid'), firmwareRecoveryImages: async () => [],
    firmwareTrustedKeys: async () => port.call('firmwareTrustedKeys'),
    firmwareVerifySignature: async args => port.call('firmwareVerifySignature', args),
    ...(platform !== 'android' ? {
      signedFirmwareBenchTarget: () => port.call<FirmwareRecoveryTarget | null>('signedFirmwareBenchTarget'),
    } : {}),
    prepareSignedFirmwareUpdate: (serial: string, mac: string, transfer: string, containerBase64: string) => {
      bridge.requireIdle(); return client.prepareSignedFirmwareUpdate(serial, mac, transfer, containerBase64);
    },
    signedFirmwareExchange: (token: string, op: number, request: number, transfer: string, body: string) => {
      bridge.requireIdle(); return client.signedFirmwareExchange(token, op, request, transfer, body);
    },
    firmwareSHA256: args => port.call('sha256', args), firmwareFetch: args => port.call('fetch', args),
    ramFirmwareInspect: json => client.ramInspect(json), ramFirmwareLoad: (id, json) => { bridge.requireIdle(); return client.ramLoad(id, json); }, ramFirmwareCancel: async () => client.ramCancel(), ramFirmwareStatus: async () => client.ramStatus(),
    ramFirmwareLoadForDevice: (id, json, target) => { bridge.requireIdle(); return client.ramLoad(id, json, target); },
    ramFirmwareInfo: id => client.ramInfo(id), ramFirmwareTrustedKeys: async () => ramReleaseKeys(),
    ramFirmwareVerifySignature: async args => {
      const key = ramTrust.keys.get(args.keyId);
      if (!key || args.algorithm !== key.algorithm) return false;
      try { return await key.verify(unbase64(args.messageBase64, 2100), unbase64(args.signatureBase64, 384)); } catch { return false; }
    },
    snapshot: async () => {
      if (platform === 'android') return { capturedAt: new Date().toISOString(), wiredPath: 'unavailable', wiredInterfaces: [], interfaces: [] };
      const adapters = await ethernetAdapters();
      const interfaces = adapters.map(n => ({ name: n.name, isUp: n.up, isRunning: n.up, type: 'wired' as const, addresses: n.ipv4 ? [n.ipv4] : [] }));
      return { capturedAt: new Date().toISOString(), wiredPath: adapters.some(n => n.up && n.ipv4) ? 'satisfied' : 'unavailable',
        wiredInterfaces: adapters.map(n => n.name), wiredPathScope: platform === 'linux' ? 'Linux physical Ethernet adapters' : 'Windows physical Ethernet adapters', interfaces };
    },
    disconnect, isConnected: async () => client.status().connected,
    connectPrototype: unavailable, readClock: unavailable, adjustFrequency: unavailable, setPPS: unavailable,
    v3Connect: unavailable, v3ReadClock: unavailable, v3ReadState: unavailable, v3StartFollower: unavailable, v3StartPacketDiagnostic: unavailable, v3Suspend: unavailable, v3StopFollower: unavailable, v3RunStatus: unavailable, v3ExportRun: unavailable, v3Disconnect: unavailable,
    v3LifecycleIdentify: unavailable, v3LifecycleStartFollower: unavailable, v3LifecycleRunStatus: unavailable, v3LifecycleStopFollower: unavailable, v3LifecycleSuspend: unavailable, v3LifecycleExportRun: unavailable, v3LifecycleDisconnect: unavailable,
  };
}
