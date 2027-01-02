import { describe, expect, it } from 'vitest';
import { firmwareReleaseService } from '../../src/features/timestick/firmware-service';
import { firmwareBase64 } from '../../src/features/timestick/firmware-catalog';
import { device, fixture, hash, trust } from './firmware-fixture';

const options = { appVersion: '1.1.1', channel: 'stable' as const };
const response = (bytes: Uint8Array) => ({ bytesBase64: firmwareBase64(bytes), size: bytes.length, sha256: hash(bytes) });
function catalog(f = fixture()) {
  return { schemaVersion: 1, releases: [{ manifest: f.manifest, manifestJSON: f.manifestJSON,
    signatureBase64: firmwareBase64(f.signature), packageSHA256: hash(f.bytes), packageBytes: f.bytes.length,
    downloadURL: `https://api.ispcs.app/v1/timestick/firmware/releases/${hash(f.bytes)}/package`,
    publishedAt: '2026-10-28T00:00:00Z' }] };
}
const json = (value: unknown) => response(new TextEncoder().encode(JSON.stringify(value)));

describe('hosted firmware service', () => {
  it('discovers signed releases and validates a fresh download without issuing device writes', async () => {
    const f = fixture(), requests: string[] = [];
    const service = firmwareReleaseService(async request => {
      requests.push(request.kind);
      if (request.kind === 'catalog') expect(new URL(request.url).searchParams.get('imageABI')).toBe(device().imageABI);
      return request.kind === 'catalog' ? json(catalog(f)) : response(f.bytes);
    }, trust, options);
    const found = await service.check(device());
    expect(found.recommended?.manifest.imageVersion).toBe('2.0.0');
    expect((await service.download(found.recommended!, device())).manifest).toEqual(f.manifest);
    expect(requests).toEqual(['catalog', 'catalog', 'package']);
  });
  it('rechecks withdrawal before downloading and rejects tampered downloads', async () => {
    const f = fixture(); let withdrawn = false, corrupt = false, downloads = 0;
    const service = firmwareReleaseService(async request => {
      if (request.kind === 'catalog') return json(withdrawn ? { schemaVersion: 1, releases: [] } : catalog(f));
      downloads++; const bytes = f.bytes.slice(); if (corrupt) bytes[bytes.length - 1] ^= 1;
      return response(bytes);
    }, trust, options);
    const release = (await service.check(device())).recommended!;
    withdrawn = true;
    await expect(service.download(release, device())).rejects.toThrow(/no longer available/);
    expect(downloads).toBe(0);
    withdrawn = false; corrupt = true;
    await expect(service.download(release, device())).rejects.toThrow(/SHA|hash|match/);
  });
  it('does not label missing trust or rejected signatures as up to date', async () => {
    let requests = 0;
    const unconfigured = firmwareReleaseService(async () => { requests++; return json(catalog()); }, { ...trust, keys: new Map() }, options);
    await expect(unconfigured.check(device())).rejects.toThrow(/not configured/);
    expect(requests).toBe(0);
    const bad = catalog(); bad.releases[0].signatureBase64 = firmwareBase64(new Uint8Array(384));
    const service = firmwareReleaseService(async () => json(bad), trust, options);
    await expect(service.check(device())).rejects.toThrow(/could not be verified/);
  });
  it('blocks a selected release that requires a newer app before downloading', async () => {
    const f = fixture({ minimumAppVersion: '2.0.0' }); let downloads = 0;
    const service = firmwareReleaseService(async request => {
      if (request.kind === 'package') downloads++;
      return json(catalog(f));
    }, trust, options);
    const found = await service.check(device());
    expect(found.recommended).toBeNull();
    await expect(service.download(found.available[0], device())).rejects.toThrow(/Update the app/);
    expect(downloads).toBe(0);
  });
});
