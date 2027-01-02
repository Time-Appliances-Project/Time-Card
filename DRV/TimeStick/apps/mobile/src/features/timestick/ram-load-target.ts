import type { NativeTimeStick, RAMFirmwareSummary } from './native';
import { requireRAMReleaseDevice, type RAMReleaseDevice } from '../../../../../packages/timestick-firmware/ram-catalog';
import { requireRAMLoadTarget, type RAMLoadTarget } from '../../../../../packages/timestick-client/ram-input';

/** Freeze the selected board before reconnect; the native QUERY checks it before CLAIM. */
export function selectedRAMLoadTarget(summary: RAMFirmwareSummary, device?: RAMReleaseDevice | null): RAMLoadTarget | undefined {
  if (summary.packageKind !== 'signed') {
    if (!summary.mac) throw new Error('The RAM package has no verified device identity.');
    return undefined;
  }
  if (!device) throw new Error('Check temporary firmware updates on the intended Time Stick before loading this signed package.');
  requireRAMReleaseDevice(device);
  if (!device.signedRAMSupported || summary.hardwareRevision !== device.hardwareRevision || summary.imageABI !== device.imageABI) throw new Error('This signed RAM package requires a compatible, qualified bootstrap.');
  const target = { mac: device.mac, serial: device.serial };
  requireRAMLoadTarget(target); return Object.freeze(target);
}

/** Read the attached bootstrap before loading; retain any previously selected board. */
export async function discoverRAMLoadTarget(summary: RAMFirmwareSummary, query: () => Promise<RAMReleaseDevice>, expected?: RAMLoadTarget) {
  if (summary.packageKind !== 'signed') throw new Error('Automatic bootstrap identification requires signed RAM firmware.');
  if (expected) requireRAMLoadTarget(expected);
  const device = await query();
  const target = selectedRAMLoadTarget(summary, device)!;
  if (expected && (target.mac !== expected.mac || target.serial !== expected.serial)) {
    throw new Error('The connected Time Stick does not match the selected device. No RAM firmware was sent.');
  }
  return { device, target };
}

export async function loadRAMForSelectedDevice(native: NativeTimeStick, id: number, json: string, summary: RAMFirmwareSummary, target?: RAMLoadTarget) {
  if (summary.packageKind === 'signed') {
    requireRAMLoadTarget(target);
    if (!native.ramFirmwareLoadForDevice) throw new Error('Update Time Card Studio to load signed RAM firmware for the selected Time Stick.');
    return native.ramFirmwareLoadForDevice(id, json, target);
  }
  if (target || !summary.mac || !native.ramFirmwareLoad) throw new Error('The pinned RAM loader is unavailable or its identity is invalid.');
  return native.ramFirmwareLoad(id, json);
}
