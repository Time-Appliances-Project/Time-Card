import { decodeFirmwareBase64, firmwareBase64, type FirmwareCatalogOptions } from './catalog';
import { compareFirmwareAppVersions, firmwareAppVersion, firmwareCounter, firmwareDigest } from './package';
import { canonicalRAMManifest, MAX_RAM_MANIFEST_BYTES, MAX_SIGNED_RAM_BYTES, signedRAMContainer, validateSignedRAMManifest, validateSignedRAMPackage,
  type RAMManifest, type RAMFirmwareTrust, type VerifiedRAMPackage } from './ram-package';

export type RAMReleaseDevice = Readonly<{
  model: 'TimeStick3'; chip: 'AX88279A'; mac: string; serial: string; hardwareRevision: string; imageABI: string;
  residentABI: number; bootloaderABI: number; minimumReleaseCounter: number; maximumCodeBytes: number;
  maximumDataBytes: number; maximumBssBytes: number; signedRAMSupported: boolean;
}>;
export type VerifiedRAMRelease = Readonly<{ purpose: 'volatile-ram'; manifest: RAMManifest; packageSHA256: string; packageBytes: number; downloadURL: string; publishedAt: string }>;
const verified = new WeakSet<VerifiedRAMRelease>();
export function requireRAMReleaseDevice(device: RAMReleaseDevice) {
  const token = (v: unknown, max: number) => typeof v === 'string' && v.length <= max && v.trim() === v && /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(v);
  if (!device || typeof device !== 'object' || Array.isArray(device) || device.model !== 'TimeStick3' || device.chip !== 'AX88279A' || !token(device.hardwareRevision, 15) || !token(device.imageABI, 31) || !token(device.serial, 31) ||
    !/^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(device.mac) || device.mac.length !== 17 || device.mac === '00:00:00:00:00:00' || (parseInt(device.mac.slice(0, 2), 16) & 1) ||
    ![device.residentABI, device.bootloaderABI, device.minimumReleaseCounter, device.maximumCodeBytes, device.maximumDataBytes, device.maximumBssBytes].every(firmwareCounter) ||
    device.residentABI < 2 || device.residentABI > 65535 || device.bootloaderABI > 65535 || typeof device.signedRAMSupported !== 'boolean' ||
    (device.signedRAMSupported && device.minimumReleaseCounter < 1) || device.maximumCodeBytes < 132 || device.maximumCodeBytes > 0x11000 ||
    device.maximumDataBytes < 4 || device.maximumDataBytes > 0x1000 || device.maximumBssBytes < device.maximumDataBytes || device.maximumBssBytes > 0x3400) throw new Error('Invalid signed RAM bootstrap identity or capabilities.');
}
export function ramReleaseCompatible(m: RAMManifest, device: RAMReleaseDevice, appVersion: string) {
  requireRAMReleaseDevice(device);
  return m.model === device.model && m.chip === device.chip && m.hardwareRevision === device.hardwareRevision && m.imageABI === device.imageABI &&
    m.releaseCounter >= device.minimumReleaseCounter && device.signedRAMSupported && device.residentABI >= m.minimumRAMLoaderABI && device.bootloaderABI >= m.minimumBootloaderABI &&
    device.maximumCodeBytes >= m.codeLength && device.maximumDataBytes >= m.dataLength && device.maximumBssBytes >= m.bssLength &&
    compareFirmwareAppVersions(appVersion, m.minimumAppVersion) >= 0;
}
export async function discoverRAMReleases(input: unknown, device: RAMReleaseDevice, trust: RAMFirmwareTrust, options: FirmwareCatalogOptions) {
  requireRAMReleaseDevice(device);
  if (trust.purpose !== 'volatile-ram' || !firmwareAppVersion(options.appVersion) || options.appVersion.trim() !== options.appVersion || !['stable', 'beta'].includes(options.channel)) throw new Error('Invalid RAM catalog policy.');
  const catalog = input as Record<string, unknown> | null;
  if (!catalog || typeof catalog !== 'object' || catalog.schemaVersion !== 2 || catalog.purpose !== 'volatile-ram' || !Array.isArray(catalog.releases) || catalog.releases.length > 100) throw new Error('Unsupported signed RAM catalog.');
  const available: VerifiedRAMRelease[] = []; let rejectedEntries = 0;
  for (const entry of catalog.releases) {
    try {
      if (!entry || typeof entry !== 'object' || typeof entry.manifestJSON !== 'string' || new TextEncoder().encode(entry.manifestJSON).length > MAX_RAM_MANIFEST_BYTES ||
        !firmwareDigest(entry.packageSHA256) || entry.packageSHA256.length !== 64 || !Number.isInteger(entry.packageBytes) || entry.packageBytes < 17 || entry.packageBytes > MAX_SIGNED_RAM_BYTES ||
        typeof entry.downloadURL !== 'string' || typeof entry.publishedAt !== 'string' || !Number.isFinite(Date.parse(entry.publishedAt))) throw new Error('Invalid RAM release metadata.');
      const url = new URL(entry.downloadURL);
      if (url.protocol !== 'https:' || url.username || url.password || url.hash || url.search || !options.allowedDownloadOrigins.has(url.origin) ||
        url.pathname !== `/v1/timestick/firmware/releases/${entry.packageSHA256}/package`) throw new Error('Untrusted RAM release address.');
      const m = await validateSignedRAMManifest(new TextEncoder().encode(entry.manifestJSON), decodeFirmwareBase64(entry.signatureBase64, 384), trust);
      if (entry.manifest !== undefined && canonicalRAMManifest(entry.manifest) !== canonicalRAMManifest(m)) throw new Error('RAM manifest copies disagree.');
      if (entry.packageBytes !== 16 + new TextEncoder().encode(entry.manifestJSON).length + 384 + m.payloadLength) throw new Error('RAM container size disagrees with signed metadata.');
      if (m.model !== device.model || m.chip !== device.chip || m.hardwareRevision !== device.hardwareRevision || m.imageABI !== device.imageABI ||
        m.releaseCounter < device.minimumReleaseCounter || (options.channel !== 'beta' && m.channel !== 'stable')) continue;
      const release = Object.freeze({ purpose: 'volatile-ram' as const, manifest: m, packageSHA256: entry.packageSHA256,
        packageBytes: entry.packageBytes, downloadURL: url.toString(), publishedAt: entry.publishedAt });
      verified.add(release); available.push(release);
    } catch { rejectedEntries++; }
  }
  available.sort((a, b) => b.manifest.releaseCounter - a.manifest.releaseCounter);
  const compatible = available.filter(release => ramReleaseCompatible(release.manifest, device, options.appVersion));
  const recommended = compatible.find(release => available.filter(other => other.manifest.releaseCounter === release.manifest.releaseCounter).length === 1) ?? null;
  return { available, recommended, rejectedEntries,
    appUpdateRequired: available.some(release => compareFirmwareAppVersions(options.appVersion, release.manifest.minimumAppVersion) < 0),
    bootstrapRequired: !device.signedRAMSupported || available.some(release => !ramReleaseCompatible(release.manifest, device, release.manifest.minimumAppVersion)) };
}
/** Publication rechecks must retain counter uniqueness, including cache restores. */
export function requirePublishedRAMRelease(available: readonly VerifiedRAMRelease[], packageSHA256: string, device: RAMReleaseDevice, appVersion: string) {
  const selected = available.find(item => item.packageSHA256 === packageSHA256);
  if (!selected || !verified.has(selected)) throw new Error('This RAM release is no longer published for this Time Stick.');
  if (available.filter(item => item.manifest.releaseCounter === selected.manifest.releaseCounter).length !== 1) throw new Error('The RAM release counter is ambiguous. Check again after the catalog is corrected.');
  if (!ramReleaseCompatible(selected.manifest, device, appVersion)) throw new Error('Update Time Card Studio or qualify the device bootstrap before loading this RAM release.');
  return selected;
}
export async function validateRAMDownload(input: Uint8Array, release: VerifiedRAMRelease, trust: RAMFirmwareTrust) {
  if (!verified.has(release) || input.length !== release.packageBytes) throw new Error('Download does not match a verified RAM release.');
  const bytes = Uint8Array.from(input), hash = await trust.sha256(bytes);
  if (!(hash instanceof Uint8Array) || hash.length !== 32 || Array.from(hash, b => b.toString(16).padStart(2, '0')).join('') !== release.packageSHA256) throw new Error('RAM download SHA-256 differs from its catalog.');
  const pkg = await validateSignedRAMPackage(bytes, trust);
  if (canonicalRAMManifest(pkg.manifest) !== canonicalRAMManifest(release.manifest)) throw new Error('RAM download manifest differs from its catalog.');
  return pkg;
}
/** A downloaded image feeds the existing RAM-only loader; it is never a TUP1 update. */
export function signedRAMLoadInput(pkg: VerifiedRAMPackage) {
  return JSON.stringify({ format: 'timestick-signed-ram-v1', packageBase64: firmwareBase64(signedRAMContainer(pkg)) });
}
