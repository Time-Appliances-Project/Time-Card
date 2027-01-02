import { describe, expect, it } from 'vitest';
import { fixture, hash, trust } from './firmware-fixture';
import { firmwareContainer, validateFirmwarePackage } from '../../src/features/timestick/firmware-package';
import { cacheFirmwarePackage, readCachedFirmwarePackage } from '../../src/features/timestick/firmware-cache';

describe('persistent firmware recovery cache', () => {
  it('retains the exact signed container and revalidates it without publication authority', async () => {
    const f = fixture({}, new Uint8Array(98304).fill(42)), pkg = await validateFirmwarePackage(f.bytes, trust);
    expect(firmwareContainer(pkg)).toEqual(f.bytes);
    const cache = cacheFirmwarePackage(pkg, hash(f.bytes));
    expect((await readCachedFirmwarePackage(cache, hash(f.bytes), trust)).manifest).toEqual(pkg.manifest);
    await expect(readCachedFirmwarePackage(cache, hash(f.bytes), { ...trust, keys: new Map() })).rejects.toThrow(/not trusted/);
  });
  it('rejects corruption, oversized data, another package and unverified structural objects', async () => {
    const f = fixture({}, new Uint8Array(98304)), pkg = await validateFirmwarePackage(f.bytes, trust);
    const cache = cacheFirmwarePackage(pkg, hash(f.bytes)), bad = JSON.parse(cache);
    bad.bytes = `AAAA${bad.bytes.slice(4)}`;
    await expect(readCachedFirmwarePackage(JSON.stringify(bad), hash(f.bytes), trust)).rejects.toThrow(/integrity/);
    await expect(readCachedFirmwarePackage(cache, '55'.repeat(32), trust)).rejects.toThrow(/match/);
    await expect(readCachedFirmwarePackage('x'.repeat(160001), hash(f.bytes), trust)).rejects.toThrow(/Invalid/);
    expect(() => cacheFirmwarePackage({ ...pkg }, hash(f.bytes))).toThrow(/verified/);
  });
});
