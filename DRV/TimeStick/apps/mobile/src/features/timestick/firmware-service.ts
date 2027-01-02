import { decodeFirmwareBase64, discoverFirmwareUpdates, validateFirmwareDownload,
  type FirmwareReleaseDevice, type VerifiedFirmwareRelease } from './firmware-catalog';
import { compareFirmwareAppVersions, type FirmwareTrust } from './firmware-package';
import { nativeFirmwareTrust } from './firmware-crypto';
import { nativeTimeStick, type NativeTimeStick } from './native';

const origin = 'https://api.ispcs.app';
const allowedDownloadOrigins = new Set([origin]);
type Download = NonNullable<NativeTimeStick['firmwareFetch']>;
type Options = Readonly<{ appVersion: string; channel: 'stable' | 'beta' }>;

/** Read-only release discovery and download. USB installation is a separate, explicit transaction. */
export function firmwareReleaseService(fetchBytes: Download, trust: FirmwareTrust, options: Options) {
  async function check(device: FirmwareReleaseDevice) {
    if (!trust.keys.size) throw new Error('Firmware release verification is not configured in this app.');
    const query = new URLSearchParams({ model: device.model, chip: device.chip,
      hardwareRevision: device.hardwareRevision, imageABI: device.imageABI,
      channel: options.channel, after: String(device.releaseCounter) });
    const result = await fetchBytes({ url: `${origin}/v1/timestick/firmware/catalog?${query}`, kind: 'catalog' });
    const bytes = decodeFirmwareBase64(result.bytesBase64, 1024 * 1024);
    if (bytes.length !== result.size) throw new Error('Firmware catalog download is incomplete.');
    const catalog: unknown = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    const found = await discoverFirmwareUpdates(catalog, device, trust, { ...options, allowedDownloadOrigins });
    if (found.rejectedEntries && !found.recommended) {
      throw new Error('Firmware releases could not be verified. Check again later.');
    }
    return found;
  }
  async function recheck(release: VerifiedFirmwareRelease, device: FirmwareReleaseDevice) {
    const fresh = await check(device);
    const selected = fresh.available.find(item => item.packageSHA256 === release.packageSHA256);
    if (!selected) throw new Error('This firmware release is no longer available for this device.');
    const manifest = selected.manifest;
    if (compareFirmwareAppVersions(options.appVersion, manifest.minimumAppVersion) < 0 ||
      device.updaterABI < manifest.minimumUpdaterABI || device.bootloaderABI < manifest.minimumBootloaderABI) {
      throw new Error('Update the app or device recovery service before using this release.');
    }
    return selected;
  }
  return {
    check,
    // The installer must recheck again before BEGIN and ACTIVATE. A download is not lasting publication authority.
    recheck,
    async download(release: VerifiedFirmwareRelease, device: FirmwareReleaseDevice) {
      const selected = await recheck(release, device);
      const result = await fetchBytes({ url: selected.downloadURL, kind: 'package' });
      const bytes = decodeFirmwareBase64(result.bytesBase64, selected.packageBytes);
      if (bytes.length !== result.size) throw new Error('Firmware package download is incomplete.');
      return validateFirmwareDownload(bytes, selected, trust);
    },
  };
}

export async function nativeFirmwareReleaseService(options: Options) {
  if (!nativeTimeStick?.firmwareFetch) throw new Error('Firmware downloads are unavailable on this platform.');
  const trust = await nativeFirmwareTrust();
  return firmwareReleaseService(nativeTimeStick.firmwareFetch.bind(nativeTimeStick), trust, options);
}
