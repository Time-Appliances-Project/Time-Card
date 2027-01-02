import type { RAMFirmwareSummary } from './native';
import { requireRAMReleaseDevice, type RAMReleaseDevice } from '../../../../../packages/timestick-firmware/ram-catalog';

export const RAM_CACHE_RELATIVE_PATH = 'TimeStick/ram-package-v1.json';
export const MAX_RAM_INPUT_BYTES = 110_000;
export const MAX_RAM_CACHE_BYTES = 240_000;
export type RAMCacheOrigin = { kind: 'local' } | { kind: 'hosted'; packageSHA256: string; device: RAMReleaseDevice };
export type RAMCacheRecord = { schemaVersion: 1; json: string; origin: RAMCacheOrigin };
export type RAMCacheStorage = {
  available: boolean;
  read(): Promise<string | null>;
  replace(text: string): Promise<void>;
  clear(): Promise<void>;
};
const length = (value: string) => new TextEncoder().encode(value).length;
function requireInput(json: unknown): asserts json is string {
  if (typeof json !== 'string' || !json || length(json) > MAX_RAM_INPUT_BYTES) throw new Error('Saved RAM package exceeds the size limit or is empty.');
}
function requireOrigin(origin: unknown): asserts origin is RAMCacheOrigin {
  if (!origin || typeof origin !== 'object' || Array.isArray(origin)) throw new Error('Invalid saved RAM package origin.');
  const value = origin as Record<string, unknown>;
  if (value.kind === 'local' && Object.keys(value).length === 1) return;
  if (value.kind !== 'hosted' || Object.keys(value).sort().join(',') !== 'device,kind,packageSHA256' ||
    typeof value.packageSHA256 !== 'string' || value.packageSHA256.length !== 64 || !/^[a-f0-9]{64}$/.test(value.packageSHA256)) throw new Error('Invalid saved RAM release metadata.');
  requireRAMReleaseDevice(value.device as RAMReleaseDevice);
}
export function encodeRAMCache(json: string, origin: RAMCacheOrigin = { kind: 'local' }) {
  requireInput(json); requireOrigin(origin);
  const text = JSON.stringify({ schemaVersion: 1, json, origin });
  if (length(text) > MAX_RAM_CACHE_BYTES) throw new Error('Saved RAM package exceeds the cache limit.');
  return text;
}
export function parseRAMCache(text: string): RAMCacheRecord {
  if (length(text) > MAX_RAM_CACHE_BYTES) throw new Error('Saved RAM package exceeds the cache limit.');
  const value = JSON.parse(text) as RAMCacheRecord;
  if (!value || Array.isArray(value) || value.schemaVersion !== 1 || Object.keys(value).sort().join(',') !== 'json,origin,schemaVersion') throw new Error('Unsupported saved RAM package.');
  requireInput(value.json); requireOrigin(value.origin);
  return value;
}

/** Local bytes never grant authority: inspect runs on every save, restore and load. */
export function ramPackageCache(storage: RAMCacheStorage, inspect: (json: string) => Promise<RAMFirmwareSummary>) {
  let tail: Promise<unknown> = Promise.resolve();
  function serial<T>(action: () => Promise<T>) {
    const work = tail.then(action, action); tail = work.catch(() => undefined); return work;
  }
  const verify = async (json: string) => { requireInput(json); return inspect(json); };
  return {
    verify,
    restore: () => serial(async () => {
      const text = await storage.read(); if (text === null) return null;
      const record = parseRAMCache(text), summary = await verify(record.json);
      return { ...record, summary };
    }),
    save: (json: string, origin: RAMCacheOrigin = { kind: 'local' }) => serial(async () => {
      const text = encodeRAMCache(json, origin), summary = await verify(json);
      if (storage.available) await storage.replace(text);
      return { json, summary, persisted: storage.available };
    }),
    clear: () => serial(() => storage.clear()),
  };
}
