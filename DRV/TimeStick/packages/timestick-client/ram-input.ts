import { MAX_SIGNED_RAM_BYTES, requireRAMAppVersion, signedRAMContents, validateSignedRAMPackage, type RAMFirmwareTrust } from '../timestick-firmware/ram-package';
import { unbase64 } from './port';
import { ramImage } from './update-wire';

export type RAMLoadTarget = Readonly<{ mac: string; serial: string }>;
export function requireRAMLoadTarget(value: unknown): asserts value is RAMLoadTarget {
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).sort().join(',') !== 'mac,serial') throw new Error('Select a valid Time Stick identity before loading signed RAM firmware.');
  const { mac, serial } = value as RAMLoadTarget;
  if (typeof mac !== 'string' || mac.length !== 17 || !/^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(mac) || mac === '00:00:00:00:00:00' || (parseInt(mac.slice(0, 2), 16) & 1) ||
    typeof serial !== 'string' || serial.length > 31 || !/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(serial) || serial.trim() !== serial) throw new Error('Invalid selected Time Stick identity.');
}

/** Explicit local wrapper, separate from the persistent firmware catalog schema. */
export async function prepareRAMInput(json: string, sha: (bytes: Uint8Array) => Promise<string>, trust: RAMFirmwareTrust, appVersion: string) {
  if (typeof json !== 'string' || json.length > 110000) throw new Error('RAM package exceeds size limit.');
  const input = JSON.parse(json);
  if (input?.format === 'timestick-signed-ram-v1') {
    if (Object.keys(input).sort().join(',') !== 'format,packageBase64') throw new Error('Invalid signed RAM input fields.');
    const pkg = await validateSignedRAMPackage(unbase64(input.packageBase64, MAX_SIGNED_RAM_BYTES), trust);
    requireRAMAppVersion(pkg, appVersion);
    const contents = signedRAMContents(pkg), m = pkg.manifest;
    return { kind: 'signed' as const, pkg, contents, summary: { mac: '', version: m.versionBytes, sha256: m.payloadSHA256,
      bytes: m.payloadLength, storage: 'ram' as const, packageKind: 'signed' as const, imageVersion: m.imageVersion, hardwareRevision: m.hardwareRevision, imageABI: m.imageABI } };
  }
  const image = await ramImage(json, sha); return { kind: 'pinned' as const, image, summary: image.summary };
}
