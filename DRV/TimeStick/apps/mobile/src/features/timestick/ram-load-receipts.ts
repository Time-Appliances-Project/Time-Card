import type { RAMFirmwareProgress, RAMFirmwareSummary } from './native';

export const RAM_LOAD_RECEIPTS_PATH = 'TimeStick/ram-load-receipts-v1.json';
export const MAX_RAM_RECEIPT_BYTES = 64_000;
const MAX_RECEIPTS = 10, MAX_CHECKPOINTS = 24;
type Stamp = { wallTime: string; monotonicMilliseconds: number | null };
type Image = Pick<RAMFirmwareSummary, 'sha256' | 'version' | 'mac' | 'bytes'>;
export type RAMLoadCheckpoint = Stamp & { source: 'app' | 'native-status'; phase: string; completedBytes: number; totalBytes: number };
type Enumeration = Stamp & { sources: { id: number; name: string }[] };
export type RAMLoadReceipt = {
  id: string; started: Stamp; ended: Stamp | null; elapsedMilliseconds: number | null;
  endpoint: { id: number; name: string | null }; image: Image; resultImage: Image | null;
  state: 'in-progress' | 'returned' | 'failed'; activationAcknowledged: boolean | null; bootVerified: boolean | null;
  error: string | null; checkpoints: RAMLoadCheckpoint[]; enumerationAfter: Enumeration[];
};
export type RAMReceiptStorage = { read(): Promise<string | null>; replace(text: string): Promise<void> };
type Clock = { wall(): number; monotonic(): number | null };
const bounded = (text: unknown, length: number) => typeof text === 'string' ? text.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '').slice(0, length) : '';
const count = (value: unknown) => Number.isSafeInteger(value) && (value as number) >= 0 && (value as number) <= 200_000;
function image(summary: RAMFirmwareSummary): Image {
  if (!summary || !/^[a-f0-9]{64}$/.test(summary.sha256) || summary.sha256.length !== 64 || !count(summary.bytes)) throw new Error('Invalid RAM load summary for receipt.');
  return { sha256: summary.sha256, version: bounded(summary.version, 64), mac: bounded(summary.mac, 17), bytes: summary.bytes };
}
function stamp(clock: Clock): Stamp {
  const wall = clock.wall(), monotonic = clock.monotonic();
  return { wallTime: new Date(wall).toISOString(), monotonicMilliseconds: monotonic !== null && Number.isFinite(monotonic) && monotonic >= 0 ? monotonic : null };
}
function validStamp(value: Stamp | null): value is Stamp {
  return !!value && typeof value.wallTime === 'string' && Number.isFinite(Date.parse(value.wallTime)) &&
    (value.monotonicMilliseconds === null || Number.isFinite(value.monotonicMilliseconds) && value.monotonicMilliseconds >= 0);
}
export function parseRAMLoadReceipts(text: string): RAMLoadReceipt[] {
  if (new TextEncoder().encode(text).length > MAX_RAM_RECEIPT_BYTES) throw new Error('RAM load receipt file exceeds its limit.');
  const document = JSON.parse(text);
  if (document?.schemaVersion !== 1 || !Array.isArray(document.receipts) || document.receipts.length > MAX_RECEIPTS) throw new Error('Unsupported RAM load receipts.');
  return document.receipts.map((r: RAMLoadReceipt) => {
    if (!r || typeof r.id !== 'string' || !/^[A-Za-z0-9.-]{1,80}$/.test(r.id) || r.id.trim() !== r.id || !validStamp(r.started) ||
      r.ended !== null && !validStamp(r.ended) || !r.endpoint || !Number.isInteger(r.endpoint.id) || r.endpoint.id < -2147483648 || r.endpoint.id > 2147483647 ||
      !['in-progress', 'returned', 'failed'].includes(r.state) || ![null, true, false].includes(r.activationAcknowledged) || ![null, true, false].includes(r.bootVerified) ||
      !Array.isArray(r.checkpoints) || r.checkpoints.length > MAX_CHECKPOINTS ||
      r.elapsedMilliseconds !== null && (!Number.isFinite(r.elapsedMilliseconds) || r.elapsedMilliseconds < 0)) throw new Error('Invalid RAM load receipt.');
    const checkpoints = r.checkpoints.map(p => {
      if (!validStamp(p) || !['app', 'native-status'].includes(p.source) || !count(p.completedBytes) || !count(p.totalBytes)) throw new Error('Invalid RAM load checkpoint.');
      return { wallTime: p.wallTime, monotonicMilliseconds: p.monotonicMilliseconds, source: p.source, phase: bounded(p.phase, 64), completedBytes: p.completedBytes, totalBytes: p.totalBytes };
    });
    if (!Array.isArray(r.enumerationAfter ?? []) || (r.enumerationAfter?.length ?? 0) > 3) throw new Error('Invalid RAM enumeration observations.');
    const enumerationAfter = (r.enumerationAfter ?? []).map(sample => {
      if (!validStamp(sample) || !Array.isArray(sample.sources) || sample.sources.length > 8) throw new Error('Invalid RAM enumeration observation.');
      const sources = sample.sources.map(source => {
        if (!Number.isInteger(source.id) || source.id < -2147483648 || source.id > 2147483647 || typeof source.name !== 'string' || !/time\s*stick|ax88279/i.test(source.name)) throw new Error('Invalid RAM enumeration source.');
        return { id: source.id, name: bounded(source.name, 128) };
      });
      return { wallTime: sample.wallTime, monotonicMilliseconds: sample.monotonicMilliseconds, sources };
    });
    // Recreate only approved fields. Never retain firmware bytes or extra metadata.
    return { id: r.id, started: { wallTime: r.started.wallTime, monotonicMilliseconds: r.started.monotonicMilliseconds },
      ended: r.ended ? { wallTime: r.ended.wallTime, monotonicMilliseconds: r.ended.monotonicMilliseconds } : null, elapsedMilliseconds: r.elapsedMilliseconds,
      endpoint: { id: r.endpoint.id, name: r.endpoint.name === null ? null : bounded(r.endpoint.name, 128) }, image: image(r.image as RAMFirmwareSummary),
      resultImage: r.resultImage ? image(r.resultImage as RAMFirmwareSummary) : null, state: r.state, activationAcknowledged: r.activationAcknowledged,
      bootVerified: r.bootVerified, error: r.error === null ? null : bounded(r.error, 1000), checkpoints, enumerationAfter };
  });
}

/** This journal records observations. Activation acknowledgement is not boot verification. */
export function ramLoadReceipts(storage: RAMReceiptStorage, clock: Clock = { wall: Date.now, monotonic: () => typeof performance === 'undefined' ? null : performance.now() }) {
  let tail: Promise<unknown> = Promise.resolve(), sequence = 0;
  const serial = <T>(action: () => Promise<T>) => { const task = tail.then(action, action); tail = task.catch(() => undefined); return task; };
  const read = async () => { const text = await storage.read(); return text === null ? [] : parseRAMLoadReceipts(text); };
  const write = async (receipts: RAMLoadReceipt[]) => {
    const retained = receipts.slice(0, MAX_RECEIPTS);
    let text = JSON.stringify({ schemaVersion: 1, receipts: retained });
    while (new TextEncoder().encode(text).length > MAX_RAM_RECEIPT_BYTES && retained.length > 1) {
      retained.pop(); text = JSON.stringify({ schemaVersion: 1, receipts: retained });
    }
    if (new TextEncoder().encode(text).length > MAX_RAM_RECEIPT_BYTES) throw new Error('RAM load receipt file exceeds its limit.');
    await storage.replace(text);
  };
  async function change(id: string, update: (receipt: RAMLoadReceipt) => boolean) {
    const records = await read(), receipt = records.find(record => record.id === id);
    if (!receipt) throw new Error('RAM load receipt is unavailable.');
    if (update(receipt)) await write(records);
    return receipt;
  }
  return {
    read: () => serial(read),
    begin: (summary: RAMFirmwareSummary, endpoint: { id: number; name?: string | null }) => serial(async () => {
      if (!Number.isInteger(endpoint.id) || endpoint.id < -2147483648 || endpoint.id > 2147483647) throw new Error('Invalid selected MIDI endpoint.');
      const started = stamp(clock), records = await read(), id = `${Date.parse(started.wallTime)}-${Math.round(started.monotonicMilliseconds ?? 0)}-${++sequence}`;
      const receipt: RAMLoadReceipt = { id, started, ended: null, elapsedMilliseconds: null, endpoint: { id: endpoint.id, name: endpoint.name ? bounded(endpoint.name, 128) : null },
        image: image(summary), resultImage: null, state: 'in-progress', activationAcknowledged: null, bootVerified: null, error: null,
        checkpoints: [{ ...started, source: 'app', phase: 'load-requested', completedBytes: 0, totalBytes: summary.bytes }], enumerationAfter: [] };
      await write([receipt, ...records]); return receipt;
    }),
    observe: (id: string, value: RAMFirmwareProgress, source: 'app' | 'native-status' = 'native-status') => serial(() => change(id, receipt => {
      if (receipt.state !== 'in-progress') return false;
      if (!count(value.completedBytes) || !count(value.totalBytes)) throw new Error('Invalid RAM progress observation.');
      const phase = bounded(value.phase, 64), previous = receipt.checkpoints.at(-1)!;
      if (source === previous.source && phase === previous.phase && value.totalBytes === previous.totalBytes && Math.abs(value.completedBytes - previous.completedBytes) < 4096) return false;
      receipt.checkpoints.push({ ...stamp(clock), source, phase, completedBytes: value.completedBytes, totalBytes: value.totalBytes });
      if (receipt.checkpoints.length > MAX_CHECKPOINTS) receipt.checkpoints.splice(1, receipt.checkpoints.length - MAX_CHECKPOINTS);
      return true;
    })),
    finish: (id: string, outcome: { result: RAMFirmwareSummary & { activationAcknowledged: boolean; bootVerified: boolean } } | { error: unknown }) => serial(() => change(id, receipt => {
      if (receipt.state !== 'in-progress') return false;
      receipt.ended = stamp(clock);
      const start = receipt.started.monotonicMilliseconds, end = receipt.ended.monotonicMilliseconds;
      receipt.elapsedMilliseconds = start !== null && end !== null && end >= start ? end - start : null;
      if ('result' in outcome) {
        receipt.state = 'returned'; receipt.resultImage = image(outcome.result);
        receipt.activationAcknowledged = outcome.result.activationAcknowledged === true; receipt.bootVerified = outcome.result.bootVerified === true;
      } else { receipt.state = 'failed'; receipt.error = bounded(outcome.error instanceof Error ? outcome.error.message : String(outcome.error), 1000); }
      return true;
    })),
    enumerate: (id: string, input: { id: number; name: string }[]) => serial(() => change(id, receipt => {
      if (receipt.activationAcknowledged !== true || receipt.enumerationAfter.length >= 3) return false;
      const sources = input.map(source => ({ id: source.id, name: bounded(source.name, 128) }))
        .filter(source => Number.isInteger(source.id) && source.id >= -2147483648 && source.id <= 2147483647 && /time\s*stick|ax88279/i.test(source.name)).slice(0, 8);
      receipt.enumerationAfter.push({ ...stamp(clock), sources }); return true;
    })),
  };
}
