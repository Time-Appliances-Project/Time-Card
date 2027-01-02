import { describe, expect, it } from 'vitest';
import { MAX_RAM_RECEIPT_BYTES, parseRAMLoadReceipts, ramLoadReceipts, RAM_LOAD_RECEIPTS_PATH } from '../../src/features/timestick/ram-load-receipts';
import type { RAMFirmwareSummary } from '../../src/features/timestick/native';
const summary: RAMFirmwareSummary = { sha256: 'ab'.repeat(32), mac: '02:00:00:00:00:01', bytes: 68_920, version: 'test-only', storage: 'ram' };
function memory() {
  let text: string | null = null, mono = 1000, wall = Date.parse('2026-10-28T00:00:00Z');
  const storage = { read: async () => text, replace: async (value: string) => { text = value; } };
  const clock = { wall: () => wall, monotonic: () => mono };
  return { storage, clock, peek: () => text, advance: (ms: number) => { mono += ms; wall += ms; }, monotonic: (value: number) => { mono = value; } };
}
describe('RAM load receipts', () => {
  it('persists intent before native submission and preserves returned ACK separately from boot verification', async () => {
    const disk = memory(), journal = ramLoadReceipts(disk.storage, disk.clock);
    expect(RAM_LOAD_RECEIPTS_PATH).toBe('TimeStick/ram-load-receipts-v1.json');
    const record = await journal.begin(summary, { id: 123, name: 'Time Stick' });
    expect(parseRAMLoadReceipts(disk.peek()!)[0]).toMatchObject({ state: 'in-progress', activationAcknowledged: null, bootVerified: null, ended: null });
    disk.advance(50); await journal.observe(record.id, { phase: 'activating', completedBytes: summary.bytes, totalBytes: summary.bytes });
    disk.advance(5); const finished = await journal.finish(record.id, { result: { ...summary, activationAcknowledged: true, bootVerified: false } });
    expect(finished).toMatchObject({ state: 'returned', activationAcknowledged: true, bootVerified: false, elapsedMilliseconds: 55, endpoint: { id: 123, name: 'Time Stick' } });
    const restored = await ramLoadReceipts(disk.storage, disk.clock).read(); expect(restored).toEqual([finished]);
    expect(restored[0].checkpoints.map(row => row.source)).toEqual(['app', 'native-status']);
    expect(restored[0].checkpoints.map(row => row.phase)).toEqual(['load-requested', 'activating']);
  });
  it('retains an interrupted call with unknown outcome and never infers an ACK from progress', async () => {
    const disk = memory(), first = ramLoadReceipts(disk.storage, disk.clock), record = await first.begin(summary, { id: 2 });
    await first.observe(record.id, { phase: 'awaiting-reconnection', completedBytes: summary.bytes, totalBytes: summary.bytes });
    const restored = (await ramLoadReceipts(disk.storage, disk.clock).read())[0];
    expect(restored.state).toBe('in-progress'); expect(restored.ended).toBeNull(); expect(restored.activationAcknowledged).toBeNull(); expect(restored.bootVerified).toBeNull();
  });
  it('records failure and lifecycle observations without assuming a successful reset or boot', async () => {
    const disk = memory(), journal = ramLoadReceipts(disk.storage, disk.clock), record = await journal.begin(summary, { id: -123 });
    await journal.observe(record.id, { phase: 'app-background', completedBytes: 100, totalBytes: summary.bytes }, 'app');
    const failed = await journal.finish(record.id, { error: new Error('USB disappeared; activation outcome unknown') });
    expect(failed).toMatchObject({ state: 'failed', activationAcknowledged: null, bootVerified: null, error: 'USB disappeared; activation outcome unknown' });
    await journal.observe(record.id, { phase: 'activating', completedBytes: 1, totalBytes: 1 });
    expect((await journal.read())[0].checkpoints.at(-1)?.phase).toBe('app-background');
  });
  it('persists three bounded read-only enumeration observations without changing boot verification', async () => {
    const disk = memory(), journal = ramLoadReceipts(disk.storage, disk.clock), record = await journal.begin(summary, { id: 1 });
    await journal.enumerate(record.id, [{ id: 1, name: 'AX88279A' }]); expect((await journal.read())[0].enumerationAfter).toHaveLength(0);
    await journal.finish(record.id, { result: { ...summary, activationAcknowledged: true, bootVerified: false } });
    for (let n = 0; n < 4; n++) { disk.advance(1000); await journal.enumerate(record.id, [{ id: 2, name: 'AX88279A' }, { id: 3, name: 'Private unrelated MIDI synth' }]); }
    const final = (await journal.read())[0]; expect(final.enumerationAfter).toHaveLength(3);
    expect(final.enumerationAfter[0].sources).toEqual([{ id: 2, name: 'AX88279A' }]); expect(final.bootVerified).toBe(false);
    expect(disk.peek()).not.toContain('Private unrelated');
  });
  it('bounds history and checkpoints and does not retain firmware payloads or extra fields', async () => {
    const disk = memory(), journal = ramLoadReceipts(disk.storage, disk.clock);
    for (let n = 0; n < 12; n++) {
      disk.advance(1);
      const record = await journal.begin({ ...summary, payload: 'PRIVATE_TEST_PAYLOAD' } as RAMFirmwareSummary, { id: n });
      for (let phase = 0; phase < 30; phase++) await journal.observe(record.id, { phase: `phase-${phase}`, completedBytes: phase, totalBytes: summary.bytes });
      await journal.finish(record.id, { error: 'x'.repeat(2000) });
    }
    const records = await journal.read(); expect(records).toHaveLength(10); expect(records[0].endpoint.id).toBe(11);
    expect(records[0].checkpoints).toHaveLength(24); expect(records[0].checkpoints[0].phase).toBe('load-requested'); expect(records[0].error).toHaveLength(1000);
    expect(disk.peek()).not.toContain('PRIVATE_TEST_PAYLOAD'); expect(disk.peek()).not.toContain('"payload"'); expect(new TextEncoder().encode(disk.peek()!).length).toBeLessThanOrEqual(MAX_RAM_RECEIPT_BYTES);
  });
  it('refuses native submission if the initial receipt cannot be persisted', async () => {
    const disk = memory(), journal = ramLoadReceipts({ ...disk.storage, replace: async () => { throw new Error('disk full'); } }, disk.clock);
    let nativeCalled = false;
    await expect((async () => { await journal.begin(summary, { id: 1 }); nativeCalled = true; })()).rejects.toThrow('disk full');
    expect(nativeCalled).toBe(false);
  });
  it('keeps failed write evidence unchanged and does not invent durations for a regressing clock', async () => {
    const disk = memory(), journal = ramLoadReceipts(disk.storage, disk.clock), record = await journal.begin(summary, { id: 1 });
    disk.monotonic(1); const result = await journal.finish(record.id, { error: 'Disconnected' }); expect(result.elapsedMilliseconds).toBeNull();
    const before = disk.peek(), denied = ramLoadReceipts({ ...disk.storage, replace: async () => { throw new Error('locked'); } }, disk.clock);
    await expect(denied.begin(summary, { id: 2 })).rejects.toThrow('locked'); expect(disk.peek()).toBe(before);
    expect(() => parseRAMLoadReceipts('x'.repeat(MAX_RAM_RECEIPT_BYTES + 1))).toThrow('limit');
    expect(() => parseRAMLoadReceipts('{"schemaVersion":2,"receipts":[]}')).toThrow('Unsupported');
  });
});
