import { canonicalFirmwareManifest, compareFirmwareAppVersions, firmwareAppVersion, firmwareCounter, firmwareDigest, firmwarePrefixHash,
  MAX_FIRMWARE_BYTES, MAX_FIRMWARE_MANIFEST_BYTES, validateFirmwareManifest, validateFirmwarePackage,
  type FirmwareManifest, type FirmwareTrust, type VerifiedFirmwarePackage } from './package';
import type { FirmwareDevice } from './update';

const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
export function firmwareBase64(bytes: Uint8Array): string {
  let result = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const n = (bytes[i] << 16) | ((bytes[i + 1] ?? 0) << 8) | (bytes[i + 2] ?? 0);
    result += alphabet[(n >>> 18) & 63] + alphabet[(n >>> 12) & 63] +
      (i + 1 < bytes.length ? alphabet[(n >>> 6) & 63] : '=') + (i + 2 < bytes.length ? alphabet[n & 63] : '=');
  }
  return result;
}
export function decodeFirmwareBase64(value: string, maximumBytes: number): Uint8Array {
  if (typeof value !== 'string' || value.length > Math.ceil(maximumBytes / 3) * 4 ||
    !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value)) throw new Error('Invalid firmware base64 encoding.');
  const padding = value.endsWith('==') ? 2 : value.endsWith('=') ? 1 : 0;
  const bytes = new Uint8Array(value.length / 4 * 3 - padding);
  if (bytes.length > maximumBytes) throw new Error('Firmware data exceeds its byte limit.');
  for (let i = 0, j = 0; i < value.length; i += 4) {
    const a = alphabet.indexOf(value[i]), b = alphabet.indexOf(value[i + 1]);
    const c = value[i + 2] === '=' ? 0 : alphabet.indexOf(value[i + 2]), d = value[i + 3] === '=' ? 0 : alphabet.indexOf(value[i + 3]);
    const n = (a << 18) | (b << 12) | (c << 6) | d;
    if (j < bytes.length) bytes[j++] = n >>> 16;
    if (j < bytes.length) bytes[j++] = (n >>> 8) & 255;
    if (j < bytes.length) bytes[j++] = n & 255;
  }
  if (firmwareBase64(bytes) !== value) throw new Error('Noncanonical firmware base64 encoding.');
  return bytes;
}
export { compareFirmwareAppVersions } from './package';
export type FirmwareReleaseDevice = Pick<FirmwareDevice, 'model' | 'chip' | 'hardwareRevision' | 'imageABI' | 'releaseCounter' | 'updaterABI' | 'bootloaderABI'>;
export type FirmwareCatalogOptions = Readonly<{ appVersion: string; channel: 'stable' | 'beta'; allowedDownloadOrigins: ReadonlySet<string> }>;
export type VerifiedFirmwareRelease = Readonly<{
  manifest: FirmwareManifest; packageSHA256: string; packageBytes: number; downloadURL: string; publishedAt: string;
}>;
const catalogVerified = new WeakSet<VerifiedFirmwareRelease>();

/** Network retrieval is separate. Only verified release notes and metadata leave this function. */
export async function discoverFirmwareUpdates(input: unknown, device: FirmwareReleaseDevice, trust: FirmwareTrust, options: FirmwareCatalogOptions) {
  if (!firmwareAppVersion(options.appVersion) || !firmwareCounter(device.releaseCounter) || !firmwareCounter(device.updaterABI) ||
    !firmwareCounter(device.bootloaderABI) || !['stable', 'beta'].includes(options.channel)) throw new Error('Invalid update compatibility settings.');
  if (!input || typeof input !== 'object') throw new Error('Invalid firmware catalog.');
  const catalog = input as Record<string, unknown>;
  if (catalog.schemaVersion !== 1 || !Array.isArray(catalog.releases) || catalog.releases.length > 100) throw new Error('Unsupported firmware catalog.');
  const releases: VerifiedFirmwareRelease[] = []; let rejectedEntries = 0;
  for (const item of catalog.releases) {
    try {
      if (!item || typeof item !== 'object' || typeof item.manifestJSON !== 'string' || item.manifestJSON.length > MAX_FIRMWARE_MANIFEST_BYTES ||
        !firmwareDigest(item.packageSHA256) || !Number.isInteger(item.packageBytes) || item.packageBytes < 17 ||
        item.packageBytes > MAX_FIRMWARE_BYTES + MAX_FIRMWARE_MANIFEST_BYTES + 528 || typeof item.downloadURL !== 'string' ||
        typeof item.publishedAt !== 'string' || !Number.isFinite(Date.parse(item.publishedAt))) throw new Error('Invalid release metadata.');
      const url = new URL(item.downloadURL);
      if (url.protocol !== 'https:' || url.username || url.password || url.hash || !options.allowedDownloadOrigins.has(url.origin) ||
        !url.pathname.endsWith(`/timestick/firmware/releases/${item.packageSHA256}/package`)) throw new Error('Untrusted firmware download address.');
      const manifest = await validateFirmwareManifest(new TextEncoder().encode(item.manifestJSON), decodeFirmwareBase64(item.signatureBase64, 512), trust);
      if (item.manifest !== undefined && canonicalFirmwareManifest(item.manifest) !== canonicalFirmwareManifest(manifest)) throw new Error('Catalog manifest copies disagree.');
      const release = Object.freeze({ manifest, packageSHA256: item.packageSHA256, packageBytes: item.packageBytes,
        downloadURL: url.toString(), publishedAt: item.publishedAt });
      catalogVerified.add(release); releases.push(release);
    } catch { rejectedEntries++; }
  }
  const matching = releases.filter(({ manifest: m }) => m.model === device.model && m.chip === device.chip &&
    m.hardwareRevision === device.hardwareRevision && m.imageABI === device.imageABI && m.releaseCounter > device.releaseCounter &&
    (options.channel === 'beta' || m.channel === 'stable'));
  const available = matching.sort((a, b) => b.manifest.releaseCounter - a.manifest.releaseCounter);
  const compatible = available.filter(({ manifest: m }) => compareFirmwareAppVersions(options.appVersion, m.minimumAppVersion) >= 0 &&
    device.updaterABI >= m.minimumUpdaterABI && device.bootloaderABI >= m.minimumBootloaderABI);
  // Ambiguous counters from different signed packages are never selected automatically.
  const recommended = compatible.find(r => available.filter(other => other.manifest.releaseCounter === r.manifest.releaseCounter).length === 1) ?? null;
  return { available, recommended, rejectedEntries,
    appUpdateRequired: available.some(r => compareFirmwareAppVersions(options.appVersion, r.manifest.minimumAppVersion) < 0),
    updaterRequired: available.some(r => device.updaterABI < r.manifest.minimumUpdaterABI || device.bootloaderABI < r.manifest.minimumBootloaderABI) };
}

/** Enforce catalog identity as well as the signature after a bounded download completes. */
export async function validateFirmwareDownload(bytes: Uint8Array, release: VerifiedFirmwareRelease, trust: FirmwareTrust): Promise<VerifiedFirmwarePackage> {
  if (!catalogVerified.has(release) || bytes.length !== release.packageBytes) throw new Error('Download does not match a verified catalog release.');
  const owned = Uint8Array.from(bytes);
  const hash = await trust.sha256(owned);
  if (!(hash instanceof Uint8Array) || hash.length !== 32 || Array.from(hash, b => b.toString(16).padStart(2, '0')).join('') !== release.packageSHA256) {
    throw new Error('Downloaded package SHA-256 does not match the catalog.');
  }
  const pkg = await validateFirmwarePackage(owned, trust);
  if (canonicalFirmwareManifest(pkg.manifest) !== canonicalFirmwareManifest(release.manifest) ||
    await firmwarePrefixHash(pkg, pkg.manifest.payloadLength) !== release.manifest.payloadSHA256) throw new Error('Downloaded firmware differs from the selected release.');
  return pkg;
}
