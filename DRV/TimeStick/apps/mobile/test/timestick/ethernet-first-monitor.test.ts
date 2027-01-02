import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { expect, it, vi } from 'vitest';
import { useMIDITiming } from '../../src/features/timestick/use-midi-timing';

const bench = vi.hoisted(() => ({
  focus: () => () => {},
  midiStatus: vi.fn(async () => ({ connected: false, shutdownError: 'Time Stick disconnected.' })),
  enumerate: vi.fn<() => Promise<unknown[]>>(),
  reset: vi.fn(async () => {}),
}));
vi.mock('expo-router', () => ({ useFocusEffect: (fn: typeof bench.focus) => { bench.focus = fn; } }));
vi.mock('react-native', () => ({
  AppState: { currentState: 'active', addEventListener: () => ({ remove() {} }) },
}));
vi.mock('../../src/features/timestick/native', () => ({
  nativeTimeStick: {
    ethernetFirstTargets: async () => [{ serial: '00000FC8', deviceMAC: 'cc:47:92:00:0f:c8' }],
    ethernetFirstReset: bench.reset, midiStatus: bench.midiStatus, midiSources: bench.enumerate,
    midiCommand: vi.fn(), midiConnect: vi.fn(), midiDisconnect: async () => {},
    midiSelectBootTiming: vi.fn(), midiFirmwareInfo: vi.fn(),
  },
}));

it('suspends background status reads during USB handoff and restores them on cancellation', async () => {
  vi.useFakeTimers();
  let controller!: ReturnType<typeof useMIDITiming>;
  function Screen() { controller = useMIDITiming(); return null; }
  renderToStaticMarkup(createElement(Screen));
  const blur = bench.focus();
  try {
    bench.enumerate.mockResolvedValue([]);
    const switching = controller.switchEthernetFirst();
    await vi.advanceTimersByTimeAsync(1500);
    expect(bench.reset).toHaveBeenCalledTimes(1);
    expect(bench.midiStatus).toHaveBeenCalledTimes(1);
    controller.cancelConnection();
    await vi.advanceTimersByTimeAsync(100);
    await switching;
    await vi.advanceTimersByTimeAsync(500);
    expect(bench.midiStatus).toHaveBeenCalledTimes(2);
  } finally {
    blur();
    vi.useRealTimers();
  }
});
