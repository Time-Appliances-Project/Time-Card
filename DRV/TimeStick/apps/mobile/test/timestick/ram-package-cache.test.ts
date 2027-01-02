import { describe, expect, it, vi } from 'vitest';
import { encodeRAMCache, MAX_RAM_CACHE_BYTES, parseRAMCache, ramPackageCache, RAM_CACHE_RELATIVE_PATH, type RAMCacheStorage } from '../../src/features/timestick/ram-package-cache';
import type { RAMFirmwareSummary } from '../../src/features/timestick/native';

const summary: RAMFirmwareSummary = { mac: '02:00:00:00:00:01', version: 'test-only', sha256: 'ab'.repeat(32), bytes: 200, storage: 'ram' };
function memory() {
  let text: string | null = null;
  const storage: RAMCacheStorage = { available: true, read: async () => text, replace: async value => { text = value; }, clear: async () => { text = null; } };
  return { storage, seed: (value: string) => { text = value; }, peek: () => text };
}
describe('private RAM package cache', () => {
  it('retains exact input across cache instances and revalidates on save, restore and load', async () => {
    const disk = memory(), inspect = vi.fn(async (_json: string) => summary), json = '{"testOnly":"local input"}';
    expect(RAM_CACHE_RELATIVE_PATH).toBe('TimeStick/ram-package-v1.json');
    const first = ramPackageCache(disk.storage, inspect); expect((await first.save(json)).persisted).toBe(true);
    const next = ramPackageCache(disk.storage, inspect), restored = await next.restore();
    expect(restored).toMatchObject({ json, origin: { kind: 'local' }, summary });
    await next.verify(restored!.json); expect(inspect.mock.calls.map(call => call[0])).toEqual([json, json, json]);
    await next.clear(); expect(await next.restore()).toBeNull();
  });
  it('accepts the documented seed envelope only after the current native verifier accepts it', async () => {
    const disk = memory(), json = '{"format":"test-only-pinned"}';
    disk.seed(JSON.stringify({ schemaVersion: 1, json, origin: { kind: 'local' } }));
    const valid = ramPackageCache(disk.storage, async value => { expect(value).toBe(json); return summary; });
    expect((await valid.restore())?.json).toBe(json);
    const revoked = ramPackageCache(disk.storage, async () => { throw new Error('no longer admitted'); });
    await expect(revoked.restore()).rejects.toThrow('no longer admitted');
    await expect(revoked.save('{"replacement":true}')).rejects.toThrow();
    expect((await valid.restore())?.json).toBe(json);
  });
  it('rejects corrupt envelopes, malformed origins, oversized UTF-8 and unsupported schemas before native verification', async () => {
    const disk = memory(), inspect = vi.fn(async () => summary), cache = ramPackageCache(disk.storage, inspect);
    for (const bad of ['{', '{"schemaVersion":2}', JSON.stringify({ schemaVersion: 1, json: '{}', origin: { kind: 'hosted', packageSHA256: 'ab'.repeat(32) } }),
      JSON.stringify({ schemaVersion: 1, json: '{}', origin: { kind: 'local' }, summary }), 'x'.repeat(MAX_RAM_CACHE_BYTES + 1)]) {
      disk.seed(bad); await expect(cache.restore()).rejects.toThrow();
    }
    await expect(cache.save('界'.repeat(40_000))).rejects.toThrow('size limit'); expect(inspect).not.toHaveBeenCalled();
    expect(() => parseRAMCache(encodeRAMCache('{}').replace('"local"', '"remote"'))).toThrow('metadata');
  });
  it('serializes an in-flight save before clear, and remains usable after a failed write', async () => {
    const disk = memory(); let ready!: () => void;
    const pending = new Promise<void>(resolve => { ready = resolve; });
    const cache = ramPackageCache(disk.storage, async () => { await pending; return summary; });
    const save = cache.save('{}'), clear = cache.clear(); ready(); await Promise.all([save, clear]); expect(disk.peek()).toBeNull();
    const failing = ramPackageCache({ ...disk.storage, replace: async () => { throw new Error('storage full'); } }, async () => summary);
    await expect(failing.save('{}')).rejects.toThrow('storage full'); await failing.clear();
  });
  it('keeps unsupported browser builds session-only without writing browser storage', async () => {
    const replace = vi.fn(), cache = ramPackageCache({ available: false, read: async () => null, clear: async () => {}, replace }, async () => summary);
    expect((await cache.save('{}')).persisted).toBe(false); expect(replace).not.toHaveBeenCalled(); expect(await cache.restore()).toBeNull();
  });
});
