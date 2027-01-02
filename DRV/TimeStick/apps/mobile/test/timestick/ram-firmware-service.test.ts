import { describe, expect, it } from 'vitest';
import { ramFirmwareReleaseService } from '../../src/features/timestick/ram-firmware-service';
import { discoverRAMReleases, ramReleaseCompatible, validateRAMDownload, type RAMReleaseDevice } from '../../../../packages/timestick-firmware/ram-catalog';
import { firmwareBase64 } from '../../../../packages/timestick-firmware/catalog';
import { prepareRAMInput } from '../../../../packages/timestick-client/ram-input';
import { canonicalRAMManifest } from '../../../../packages/timestick-firmware/ram-package';
import { ramHash, ramTestTrust, signedRAMFixture } from './signed-ram-fixture';

const options = { appVersion: '1.1.1', channel: 'stable' as const, allowedDownloadOrigins: new Set(['https://api.ispcs.app']) };
const device = (overrides: Partial<RAMReleaseDevice> = {}): RAMReleaseDevice => ({ model: 'TimeStick3', chip: 'AX88279A', mac: '02:00:00:00:00:01', serial: 'TEST0001',
  hardwareRevision: 'test-v3', imageABI: 'tstk-tvr1-rv32-v1', residentABI: 2, bootloaderABI: 1, minimumReleaseCounter: 1,
  maximumCodeBytes: 0x11000, maximumDataBytes: 0x1000, maximumBssBytes: 0x3400, signedRAMSupported: true, ...overrides });
const hash = (bytes: Uint8Array) => Buffer.from(ramHash(bytes)).toString('hex');
const response = (bytes: Uint8Array) => ({ bytesBase64: firmwareBase64(bytes), size: bytes.length, sha256: hash(bytes) });
const json = (value: unknown) => response(new TextEncoder().encode(JSON.stringify(value)));
function entry(f = signedRAMFixture({ channel: 'stable' })) {
  const length = new DataView(f.bytes.buffer).getUint32(8, true);
  return { manifest: f.manifest, manifestJSON: canonicalRAMManifest(f.manifest), signatureBase64: firmwareBase64(f.bytes.slice(16 + length, 16 + length + 384)),
    packageSHA256: hash(f.bytes), packageBytes: f.bytes.length, downloadURL: `https://api.ispcs.app/v1/timestick/firmware/releases/${hash(f.bytes)}/package`, publishedAt: '2026-10-28T00:00:00Z' };
}
const catalog = (...releases: ReturnType<typeof entry>[]) => ({ schemaVersion: 2, purpose: 'volatile-ram', releases });

describe('hosted signed RAM releases', () => {
  it('uses purpose and ABI before pagination, and includes a release equal to the resident floor', async () => {
    const f = signedRAMFixture({ channel: 'stable' }), requests: string[] = [];
    const service = ramFirmwareReleaseService(async request => {
      requests.push(request.kind);
      if (request.kind === 'catalog') {
        const url = new URL(request.url); expect(url.searchParams.get('purpose')).toBe('volatile-ram'); expect(url.searchParams.get('imageABI')).toBe(device().imageABI); expect(url.searchParams.get('after')).toBe('0');
        return json(catalog(entry(f)));
      }
      return response(f.bytes);
    }, ramTestTrust, options);
    const result = await service.check(device()); expect(result.recommended?.manifest.releaseCounter).toBe(1);
    const downloaded = await service.download(result.recommended!, device());
    expect(downloaded.pkg.manifest).toEqual(f.manifest);
    expect((await prepareRAMInput(downloaded.json, async bytes => hash(bytes), ramTestTrust, '1.1.1')).kind).toBe('signed');
    expect(requests).toEqual(['catalog', 'catalog', 'package']);
    // A RAM release can be loaded again after power removal. A successful
    // transfer never changes this resident-provided minimum into an installed counter.
    expect((await service.check(device())).recommended?.manifest.releaseCounter).toBe(1);
  });
  it('distinguishes app, bootstrap and memory prerequisites from an available release', async () => {
    const f = signedRAMFixture({ channel: 'stable', minimumAppVersion: '2.0.0', minimumRAMLoaderABI: 3 });
    const result = await discoverRAMReleases(catalog(entry(f)), device(), ramTestTrust, options);
    expect(result.available).toHaveLength(1); expect(result.recommended).toBeNull(); expect(result.appUpdateRequired).toBe(true); expect(result.bootstrapRequired).toBe(true);
    const unsupported = await discoverRAMReleases(catalog(entry()), device({ signedRAMSupported: false, minimumReleaseCounter: 0 }), ramTestTrust, options);
    expect(unsupported.recommended).toBeNull(); expect(unsupported.bootstrapRequired).toBe(true);
    expect((await discoverRAMReleases(catalog(entry()), device({ maximumDataBytes: 4 }), ramTestTrust, options)).recommended).toBeNull();
  });
  it('does not infer current availability when the trust policy is empty or signatures are rejected', async () => {
    let requests = 0;
    const service = ramFirmwareReleaseService(async () => { requests++; return json(catalog(entry())); }, { ...ramTestTrust, keys: new Map() }, options);
    await expect(service.check(device())).rejects.toThrow('not configured'); expect(requests).toBe(0);
    const invalid = entry(); invalid.signatureBase64 = firmwareBase64(new Uint8Array(384));
    const rejected = ramFirmwareReleaseService(async () => json(catalog(invalid)), ramTestTrust, options);
    await expect(rejected.check(device())).rejects.toThrow('could not be verified');
  });
  it('rejects persistent catalogs, unauthenticated copies, redirects and signed container length inconsistencies', async () => {
    await expect(discoverRAMReleases({ schemaVersion: 1, releases: [] }, device(), ramTestTrust, options)).rejects.toThrow('Unsupported');
    const valid = entry(), rows = [{ ...valid, downloadURL: valid.downloadURL + '?redirect=1' }, { ...valid, packageBytes: valid.packageBytes + 1 },
      { ...valid, manifest: { ...valid.manifest, releaseCounter: 99 } }, { ...valid, downloadURL: valid.downloadURL.replace('api.ispcs.app', 'other.example') }];
    const found = await discoverRAMReleases(catalog(...rows), device(), ramTestTrust, options);
    expect(found.rejectedEntries).toBe(4); expect(found.recommended).toBeNull();
    expect((await discoverRAMReleases(catalog(valid), device({ imageABI: 'other-v1' }), ramTestTrust, options)).available).toHaveLength(0);
    expect((await discoverRAMReleases(catalog(valid), device({ minimumReleaseCounter: 2 }), ramTestTrust, options)).available).toHaveLength(0);
  });
  it('rechecks withdrawal before download and rejects changed bytes or unbranded metadata', async () => {
    const f = signedRAMFixture({ channel: 'stable' }); let withdrawn = false, corrupt = false, downloads = 0;
    const service = ramFirmwareReleaseService(async request => {
      if (request.kind === 'catalog') return json(catalog(...(withdrawn ? [] : [entry(f)])));
      downloads++; const bytes = f.bytes.slice(); if (corrupt) bytes[bytes.length - 1] ^= 1; return response(bytes);
    }, ramTestTrust, options);
    const release = (await service.check(device())).recommended!;
    withdrawn = true; await expect(service.download(release, device())).rejects.toThrow('no longer published'); expect(downloads).toBe(0);
    withdrawn = false; corrupt = true; await expect(service.download(release, device())).rejects.toThrow('SHA-256');
    await expect(validateRAMDownload(f.bytes, { ...release }, ramTestTrust)).rejects.toThrow('verified RAM');
  });
  it('refuses incompatible or ambiguous recommendations and checks publication again before loading', async () => {
    const first = signedRAMFixture({ channel: 'stable' }), second = signedRAMFixture({ channel: 'stable', imageVersion: 'same-counter' });
    expect((await discoverRAMReleases(catalog(entry(first), entry(second)), device(), ramTestTrust, options)).recommended).toBeNull();
    let withdrawn = false;
    const service = ramFirmwareReleaseService(async () => json(catalog(...(withdrawn ? [] : [entry(first)]))), ramTestTrust, options);
    const release = (await service.check(device())).recommended!;
    await expect(service.recheck(release, device({ signedRAMSupported: false }))).rejects.toThrow('qualify');
    withdrawn = true; await expect(service.recheck(release, device())).rejects.toThrow('no longer published');
  });
  it('restores hosted cache only with fresh publication and exact package verification', async () => {
    const f = signedRAMFixture({ channel: 'stable' }); let withdrawn = false;
    const service = ramFirmwareReleaseService(async () => json(catalog(...(withdrawn ? [] : [entry(f)]))), ramTestTrust, options);
    const saved = JSON.stringify({ format: 'timestick-signed-ram-v1', packageBase64: firmwareBase64(f.bytes) });
    expect((await service.restoreCached(saved, hash(f.bytes), device())).release.packageSHA256).toBe(hash(f.bytes));
    const changed = f.bytes.slice(); changed[changed.length - 1] ^= 1;
    await expect(service.restoreCached(JSON.stringify({ format: 'timestick-signed-ram-v1', packageBase64: firmwareBase64(changed) }), hash(f.bytes), device())).rejects.toThrow('SHA-256');
    withdrawn = true; await expect(service.restoreCached(saved, hash(f.bytes), device())).rejects.toThrow('no longer published');
  });
  it('blocks a previously selected or cached release when its counter becomes ambiguous', async () => {
    const first = signedRAMFixture({ channel: 'stable' }), conflict = signedRAMFixture({ channel: 'stable', imageVersion: 'counter-conflict' });
    let ambiguous = false, downloads = 0;
    const service = ramFirmwareReleaseService(async request => {
      if (request.kind === 'package') { downloads++; return response(first.bytes); }
      return json(catalog(entry(first), ...(ambiguous ? [entry(conflict)] : [])));
    }, ramTestTrust, options);
    const release = (await service.check(device())).recommended!;
    ambiguous = true;
    await expect(service.recheck(release, device())).rejects.toThrow('ambiguous');
    await expect(service.download(release, device())).rejects.toThrow('ambiguous'); expect(downloads).toBe(0);
    await expect(service.restoreCached(JSON.stringify({ format: 'timestick-signed-ram-v1', packageBase64: firmwareBase64(first.bytes) }), hash(first.bytes), device())).rejects.toThrow('ambiguous');
  });
  it('checks complete hardware and counter compatibility when called outside discovery', () => {
    const manifest = signedRAMFixture({ channel: 'stable' }).manifest;
    expect(ramReleaseCompatible(manifest, device(), '1.1.1')).toBe(true);
    for (const target of [device({ hardwareRevision: 'other-v3' }), device({ imageABI: 'other-v1' }), device({ minimumReleaseCounter: 2 })]) {
      expect(ramReleaseCompatible(manifest, target, '1.1.1')).toBe(false);
    }
    expect(() => ramReleaseCompatible(manifest, null as unknown as RAMReleaseDevice, '1.1.1')).toThrow('bootstrap identity');
  });
  it('uses one generic signed payload for another compatible identity without changing its signature', async () => {
    const f = signedRAMFixture({ channel: 'stable' });
    const service = ramFirmwareReleaseService(async request => request.kind === 'catalog' ? json(catalog(entry(f))) : response(f.bytes), ramTestTrust, options);
    const first = (await service.check(device())).recommended!;
    const other = device({ mac: '02:00:00:00:00:02', serial: 'TEST0002' });
    const second = await service.download(first, other);
    expect(second.pkg.manifest.payloadSHA256).toBe(first.manifest.payloadSHA256);
    expect(second.release.packageSHA256).toBe(first.packageSHA256);
    expect(second.json).not.toContain(other.mac); // Board binding occurs in the native claim, not by modifying signed bytes.
  });
});
