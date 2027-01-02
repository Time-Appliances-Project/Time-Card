import { isDesktop, desktopInvoke } from '@/utils/desktop';
import { portableTimeStick } from '@/features/timestick/portable-native';
import type { NativeTimeStick } from '@/features/timestick/native';

const shared = [
  "factorySetupDevices",
  "factorySetupStatus",
  "factorySetupInstall",
  "prepareSignedFirmwareUpdate",
  "signedFirmwareExchange",
  "firmwareTrustedKeys",
  "firmwareVerifySignature",
  "firmwareSHA256",
  "firmwareFetch",
  "clockBridgeStatus",
  "clockBridgeStart",
  "clockBridgeStop",
  "clockPulseStart",
  "clockPulsePreview",
  "clockPulseStop",
  "midiCommand",
  "midiConfigureServo",
  "midiDomain",
  "midiRate",
  "midiSelectRole",
  "midiGNSSCommand",
  "ramFirmwareInspect",
  "ramFirmwareLoad",
  "ramFirmwareStatus",
  "ramFirmwareLoadForDevice",
  "ramFirmwareTrustedKeys",
  "ramFirmwareVerifySignature",
  "ramFirmwareInfo",
  "ramFirmwareCancel",
  "firmwareRecoveryImages",
  "firmwareTransferID",
  "midiFirmwareExchange",
  "midiFirmwareInfo",
  "midiSources",
  "midiConnect",
  "midiStatus",
  "midiSavedRuns",
  "midiReadRun",
  "midiExportRun",
  "midiDisconnect",
  "midiSelectBootTiming",
  "ethernetFirstReset",
  "ethernetFirstTargets",
  "ethernetBootstrapDevices",
  "ethernetForwardingCheck",
  "ethernetEnterBootstrap",
  "ncmConnect",
  "ncmCommand",
  "ncmStatus",
  "ncmDisconnect",
  "ncmExportRun",
  "snapshot"
];
const mac = ["startupSetup","includedFirmwarePackage","verifyIncludedFirmwareSignature","includedFirmwareExchange"];
const channel = (globalThis as any).webkit?.messageHandlers?.timeStick;
export const appleCall = (method: string, ...args: unknown[]) => channel.postMessage({method, args});
export const nativeTimeStick: NativeTimeStick | null = isDesktop()
  ? portableTimeStick(desktopInvoke, navigator.platform.startsWith('Win') ? 'windows' : 'linux')
  : channel ? Object.fromEntries([ ...shared, ...((window as any).studioMac ? mac : []) ]
    .map(method => [method, (...args: unknown[]) => appleCall(method, ...args)])) as NativeTimeStick : null;
