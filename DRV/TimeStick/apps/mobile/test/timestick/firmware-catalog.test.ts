import { describe, expect, it } from 'vitest';
import { compareFirmwareAppVersions, decodeFirmwareBase64, discoverFirmwareUpdates, firmwareBase64,
  validateFirmwareDownload } from '../../src/features/timestick/firmware-catalog';
import { device, fixture, hash, trust } from './firmware-fixture';
const options = { appVersion: '1.1.1', channel: 'stable' as 'stable' | 'beta', allowedDownloadOrigins: new Set(['https://api.ispcs.app']) };
const release = (f = fixture()) => ({ manifest: f.manifest, manifestJSON: f.manifestJSON, signatureBase64: firmwareBase64(f.signature),
  packageSHA256: hash(f.bytes), packageBytes: f.bytes.length, downloadURL: `https://api.ispcs.app/v1/timestick/firmware/releases/${hash(f.bytes)}/package`,
  publishedAt: '2026-10-28T00:00:00Z' });
const catalog = (...releases: unknown[]) => ({ schemaVersion: 1, releases });
describe('firmware release discovery', () => {
  it('uses signed channel and monotonic counters, with beta available only by explicit selection', async () => {
    const stable = fixture(), beta = fixture({ channel: 'beta', releaseCounter: 3, imageVersion: '2.1.0-beta' });
    const input = catalog(release(stable), release(beta));
    expect((await discoverFirmwareUpdates(input, device(), trust, options)).recommended?.manifest.releaseCounter).toBe(2);
    expect((await discoverFirmwareUpdates(input, device(), trust, { ...options, channel: 'beta' })).recommended?.manifest.releaseCounter).toBe(3);
    expect((await discoverFirmwareUpdates(input, device({ releaseCounter: 3 }), trust, options)).available).toEqual([]);
  });
  it('distinguishes app or updater prerequisites from an installable release', async () => {
    const input = catalog(release(fixture({ minimumAppVersion: '1.2.0', minimumUpdaterABI: 2 })));
    const result = await discoverFirmwareUpdates(input, device(), trust, options);
    expect(result.available).toHaveLength(1); expect(result.recommended).toBeNull();
    expect(result.appUpdateRequired).toBe(true); expect(result.updaterRequired).toBe(true);
    expect(compareFirmwareAppVersions('1.10.0', '1.2.0')).toBe(1);
    expect(compareFirmwareAppVersions('1.1.1', '1.1.1')).toBe(0);
    expect(() => compareFirmwareAppVersions('1.01.1', '1.1.1')).toThrow();
  });
  it('excludes wrong hardware, malformed or unsigned metadata and off-domain downloads', async () => {
    const good = release();
    const rows = [{ ...good, downloadURL: good.downloadURL.replace('api.ispcs.app', 'example.com') },
      { ...good, manifestJSON: good.manifestJSON.replace('Test fixture only.', 'Unverified claims.') },
      { ...good, manifest: { ...good.manifest, releaseCounter: 99 } }, { ...good, signatureBase64: 'AAAA' }];
    const result = await discoverFirmwareUpdates(catalog(...rows), device(), trust, options);
    expect(result.rejectedEntries).toBe(4); expect(result.available).toEqual([]);
    expect((await discoverFirmwareUpdates(catalog(good), device({ hardwareRevision: 'other' }), trust, options)).available).toEqual([]);
    expect((await discoverFirmwareUpdates(catalog(good), device(), { ...trust, keys: new Map() }, options)).rejectedEntries).toBe(1);
  });
  it('will not automatically choose ambiguous release counters', async () => {
    const result = await discoverFirmwareUpdates(catalog(release(fixture()), release(fixture({ imageVersion: '2.0.1' }))), device(), trust, options);
    expect(result.recommended).toBeNull();
  });
  it('binds the downloaded bytes to the verified catalog, then rechecks package authenticity', async () => {
    const f = fixture(), result = await discoverFirmwareUpdates(catalog(release(f)), device(), trust, options);
    const pkg = await validateFirmwareDownload(f.bytes, result.recommended!, trust);
    expect(pkg.manifest.payloadSHA256).toBe(f.manifest.payloadSHA256);
    const changed = f.bytes.slice(); changed[changed.length - 1] ^= 1;
    await expect(validateFirmwareDownload(changed, result.recommended!, trust)).rejects.toThrow(/SHA-256/);
    await expect(validateFirmwareDownload(f.bytes, { ...result.recommended! }, trust)).rejects.toThrow(/verified catalog/);
    await expect(validateFirmwareDownload(f.bytes, result.recommended!, { ...trust, keys: new Map() })).rejects.toThrow(/not trusted/);
  });
  it('uses bounded canonical base64 without relying on browser globals', () => {
    for (const bytes of [new Uint8Array(), Uint8Array.of(0), Uint8Array.of(0xff, 0x12), Uint8Array.of(1, 2, 3, 4)]) {
      expect(decodeFirmwareBase64(firmwareBase64(bytes), 4)).toEqual(bytes);
    }
    for (const value of ['AB==', 'AAB=', 'AA', 'AA==\n', '%%==', 'AAAAAA==']) expect(() => decodeFirmwareBase64(value, 3)).toThrow();
  });
});
