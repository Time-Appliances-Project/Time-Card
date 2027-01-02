import { describe, expect, it, vi } from 'vitest';
import { prepareTimingConnection } from '../../src/features/timestick/auto-connect';
function fixture() { let time = 0; return { now: () => time, load: vi.fn(async () => {}), sources: vi.fn(async () => [{ id: 7, name: 'AX88279A' }]), connect: vi.fn(async (_id: number) => {}), cancelled: () => false, wait: vi.fn(async (ms: number) => { time += ms; }) }; }
describe('automatic timing connection', () => {
  it('loads once, allows USB re-enumeration, and connects only the Time Stick', async () => {
    const f = fixture(); f.sources.mockResolvedValue([{ id: 8, name: 'Keyboard' }, { id: 9, name: 'AX88279A' }]);
    await prepareTimingConnection(f); expect(f.load).toHaveBeenCalledTimes(1); expect(f.wait).toHaveBeenCalledWith(1200); expect(f.connect).toHaveBeenCalledExactlyOnceWith(9);
  });
  it('waits through delayed enumeration without repeating the load', async () => {
    const f = fixture(); f.sources.mockResolvedValueOnce([]).mockResolvedValueOnce([]);
    await prepareTimingConnection(f);
    expect(f.sources).toHaveBeenCalledTimes(3); expect(f.load).toHaveBeenCalledTimes(1);
    expect(f.connect).toHaveBeenCalledExactlyOnceWith(7);
  });
  it('honors cancellation during enumeration and rejects a regressing clock', async () => {
    const f = fixture(); let cancelled = false; f.cancelled = () => cancelled;
    f.sources.mockImplementation(async () => { cancelled = true; return []; });
    await expect(prepareTimingConnection(f)).rejects.toThrow('cancelled'); expect(f.connect).not.toHaveBeenCalled();
    const g = fixture(); let ticks = 0; g.now = () => ticks++ ? -1 : 0;
    await expect(prepareTimingConnection(g)).rejects.toThrow('has not appeared'); expect(g.connect).not.toHaveBeenCalled();
  });
  it('never connects after a load failure and never retries a firmware mutation', async () => {
    const f = fixture(); f.load.mockRejectedValue(new Error('Device refused')); await expect(prepareTimingConnection(f)).rejects.toThrow('Device refused'); expect(f.load).toHaveBeenCalledTimes(1); expect(f.connect).not.toHaveBeenCalled();
  });
  it('honors cancellation before loading and after activation', async () => {
    const f = fixture(); f.cancelled = () => true; await expect(prepareTimingConnection(f)).rejects.toThrow('cancelled'); expect(f.load).not.toHaveBeenCalled();
    let cancelled = false; f.cancelled = () => cancelled; f.load.mockImplementation(async () => { cancelled = true; }); await expect(prepareTimingConnection(f)).rejects.toThrow('cancelled'); expect(f.connect).not.toHaveBeenCalled();
  });
  it('does not choose between ambiguous accessories or connect an unrelated MIDI device', async () => {
    for (const sources of [[{ id: 2, name: 'Keyboard' }], [{ id: 1, name: 'AX88279A' }, { id: 2, name: 'AX88279A' }]]) {
      const f = fixture(); f.sources.mockResolvedValue(sources); await expect(prepareTimingConnection(f)).rejects.toThrow(sources.length > 1 ? 'Select the intended' : 'has not appeared'); expect(f.connect).not.toHaveBeenCalled();
    }
  });
});
