import { decodeFirmwareBase64 } from '../../../../../packages/timestick-firmware/catalog';
import { discoverRAMReleases, requirePublishedRAMRelease, requireRAMReleaseDevice, signedRAMLoadInput, validateRAMDownload,
  type RAMReleaseDevice, type VerifiedRAMRelease } from '../../../../../packages/timestick-firmware/ram-catalog';
import { MAX_SIGNED_RAM_BYTES, type RAMFirmwareTrust } from '../../../../../packages/timestick-firmware/ram-package';
import { nativeTimeStick, type NativeTimeStick } from './native';
import { nativeRAMFirmwareTrust } from './ram-firmware-crypto';

const origin = 'https://api.ispcs.app', allowedDownloadOrigins = new Set([origin]);
type Options = Readonly<{ appVersion: string; channel: 'stable' | 'beta' }>;
export function ramFirmwareReleaseService(fetchBytes: NonNullable<NativeTimeStick['firmwareFetch']>, trust: RAMFirmwareTrust, options: Options) {
  async function check(device: RAMReleaseDevice) {
    if (!trust.keys.size || trust.purpose !== 'volatile-ram') throw new Error('Signed RAM release verification is not configured in this app.');
    requireRAMReleaseDevice(device);
    const query = new URLSearchParams({ purpose: 'volatile-ram', model: device.model, chip: device.chip, hardwareRevision: device.hardwareRevision,
      imageABI: device.imageABI, channel: options.channel, after: String(Math.max(0, device.minimumReleaseCounter - 1)) });
    const downloaded = await fetchBytes({ url: `${origin}/v1/timestick/firmware/catalog?${query}`, kind: 'catalog' });
    const bytes = decodeFirmwareBase64(downloaded.bytesBase64, 1024 * 1024);
    if (bytes.length !== downloaded.size) throw new Error('RAM catalog download is incomplete.');
    const found = await discoverRAMReleases(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)), device, trust, { ...options, allowedDownloadOrigins });
    if (found.rejectedEntries && !found.recommended) throw new Error('RAM releases could not be verified. Check again later.');
    return found;
  }
  async function recheck(release: VerifiedRAMRelease, device: RAMReleaseDevice) {
    const fresh = await check(device);
    return requirePublishedRAMRelease(fresh.available, release.packageSHA256, device, options.appVersion);
  }
  return { check, recheck,
    async restoreCached(json: string, packageSHA256: string, device: RAMReleaseDevice) {
      if (new TextEncoder().encode(json).length > 110_000) throw new Error('Saved RAM package exceeds the size limit.');
      const input = JSON.parse(json);
      if (!input || input.format !== 'timestick-signed-ram-v1' || Object.keys(input).sort().join(',') !== 'format,packageBase64') throw new Error('Invalid saved signed RAM package.');
      const catalog = await check(device), selected = requirePublishedRAMRelease(catalog.available, packageSHA256, device, options.appVersion);
      const pkg = await validateRAMDownload(decodeFirmwareBase64(input.packageBase64, MAX_SIGNED_RAM_BYTES), selected, trust);
      return { pkg, json: signedRAMLoadInput(pkg), release: selected };
    },
    async download(release: VerifiedRAMRelease, device: RAMReleaseDevice) {
      const selected = await recheck(release, device), result = await fetchBytes({ url: selected.downloadURL, kind: 'package' });
      const bytes = decodeFirmwareBase64(result.bytesBase64, selected.packageBytes);
      if (bytes.length !== result.size) throw new Error('RAM firmware download is incomplete.');
      const pkg = await validateRAMDownload(bytes, selected, trust);
      return { pkg, json: signedRAMLoadInput(pkg), release: selected };
    },
  };
}
export async function nativeRAMFirmwareReleaseService(options: Options) {
  if (!nativeTimeStick?.firmwareFetch) throw new Error('RAM firmware downloads are unavailable on this platform.');
  return ramFirmwareReleaseService(nativeTimeStick.firmwareFetch.bind(nativeTimeStick), await nativeRAMFirmwareTrust(), options);
}
