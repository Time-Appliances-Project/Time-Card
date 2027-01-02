import { decodeFirmwareBase64, firmwareBase64 } from './firmware-catalog';
import { firmwareContainer, firmwareDigest, validateFirmwarePackage, type FirmwareTrust, type VerifiedFirmwarePackage } from './firmware-package';

// One bounded, signed package is retained locally for interrupted-update recovery.
// Publication must still be checked before continuing or activating a staged image.
export function cacheFirmwarePackage(pkg: VerifiedFirmwarePackage, packageSHA256: string) {
  if (!firmwareDigest(packageSHA256) || pkg.manifest.payloadLength !== 98304) throw new Error('Invalid firmware cache package.');
  return JSON.stringify({ schemaVersion: 1, packageSHA256, bytes: firmwareBase64(firmwareContainer(pkg)) });
}
export async function readCachedFirmwarePackage(text: string, expectedHash: string, trust: FirmwareTrust) {
  if (text.length > 160_000 || !firmwareDigest(expectedHash)) throw new Error('Invalid firmware cache.');
  const value = JSON.parse(text) as { schemaVersion: number; packageSHA256: string; bytes: string };
  if (value?.schemaVersion !== 1 || value.packageSHA256 !== expectedHash) throw new Error('Cached firmware does not match the saved update.');
  const bytes = decodeFirmwareBase64(value.bytes, 116_000), digest = await trust.sha256(bytes);
  if (digest.length !== 32 || Array.from(digest, b => b.toString(16).padStart(2, '0')).join('') !== expectedHash) throw new Error('Cached firmware integrity check failed.');
  const pkg = await validateFirmwarePackage(bytes, trust);
  if (pkg.manifest.payloadLength !== 98304) throw new Error('Invalid cached slot image.');
  return pkg;
}
