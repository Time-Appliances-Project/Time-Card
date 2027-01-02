import { createElement, type ReactNode } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { V3MeasuredSample, V3RunStatus } from '../../src/features/timestick/native';
import { defaultConfig } from '../../src/features/timestick/model';
import type { TimingSample } from '../../src/features/timestick/simulation';
import type { TimeStickCockpitProps } from '../../src/features/timestick/cockpit';
import { palette } from '../../src/theme/tokens';
import { defaultHardwareDraft, v3Capabilities } from '../../src/features/timestick/v3-hardware';

const host = vi.hoisted(() => ({ width: 1200, height: 900, scale: 1, fontScale: 1,
  controls: [] as { label: string; disabled: boolean; onPress: () => void }[],
  telemetry: vi.fn(), exportFile: vi.fn().mockResolvedValue(undefined), layouts: [] as unknown[] }));
vi.mock('react-native', async () => {
  const { createElement } = await import('react');
  const node = ({ children, accessibilityLabel, style }: { children?: ReactNode; accessibilityLabel?: string; style?: unknown }) => {
    host.layouts.push(style);
    return createElement('div', { 'aria-label': accessibilityLabel }, children);
  };
  const pressable = ({ children, accessibilityLabel, disabled = false, onPress }: {
    children?: ReactNode; accessibilityLabel: string; disabled?: boolean; onPress: () => void;
  }) => {
    host.controls.push({ label: accessibilityLabel, disabled, onPress });
    return createElement('button', { 'aria-label': accessibilityLabel, disabled }, children);
  };
  return { View: node, Pressable: pressable, StyleSheet: { create: (value: unknown) => value }, useWindowDimensions: () => host,
    AccessibilityInfo: { isReduceMotionEnabled: async () => false, addEventListener: () => ({ remove: vi.fn() }) },
    AppState: { currentState: 'active', addEventListener: () => ({ remove: vi.fn() }) } };
});
vi.mock('react-native-svg', () => ({ default: 'svg', Circle: 'circle', G: 'g', Line: 'line', Path: 'path', Rect: 'rect', Text: 'text' }));
vi.mock('react-native-reanimated', async () => {
  const { createElement } = await import('react');
  return { default: { createAnimatedComponent: (component: string) => ({ animatedProps, ...props }: { animatedProps?: object }) =>
    createElement(component, { ...props, ...animatedProps }) },
  useSharedValue: (value: number) => ({ value }), useAnimatedProps: (callback: () => object) => callback(),
  cancelAnimation: vi.fn(), withTiming: (value: number) => value, Easing: { linear: (value: number) => value }, ReduceMotion: { System: 'system' } };
});
vi.mock('@/components/text', async () => {
  const { createElement } = await import('react');
  return { Text: ({ children }: { children?: ReactNode }) => createElement('span', null, children) };
});
vi.mock('../../src/features/timestick/export', () => ({ exportTimeStickFile: host.exportFile }));
vi.mock('../../src/features/timestick/v3-hardware-panel', () => ({
  V3DevicePanel: () => null, V3FollowerPanel: () => null, V3RunPanel: () => null,
}));
vi.mock('../../src/features/timestick/telemetry-dashboard', () => ({
  TelemetryDashboard: (props: unknown) => { host.telemetry(props); return null; },
}));
const { TimeStickCockpit, CockpitLesson } = await import('../../src/features/timestick/cockpit');
const { CockpitDiagram, CockpitTimestamps, cockpitColors } = await import('../../src/features/timestick/cockpit-diagram');
const { buildHardwareCockpit } = await import('../../src/features/timestick/cockpit-data');

const point = (extra: Partial<V3MeasuredSample> = {}): V3MeasuredSample => ({
  hostMonotonicNanoseconds: '501234567890', generation: 3, syncSequence: 65535, delaySequence: 17, cookie: 42,
  offsetNanoseconds: 25, meanPathDelayNanoseconds: 240, acknowledgedCorrectionPPB: -16,
  t1: '281474976710654.999999999', t2: '281474976710655.000000264',
  t3: '281474976710655.001000264', t4: '281474976710655.001000479', ...extra,
});
const status = (samples = [point()], extra: Partial<V3RunStatus> = {}): V3RunStatus => ({
  connected: true, running: false, state: 'completed', stage: 'Completed with final zero acknowledged',
  runId: 'real-1', samples, frequencyRestoration: 'verified', restorationExplanation: 'Final zero was acknowledged.',
  measuredControlRunCompleted: true, ptpSynchronized: false, reportAvailable: true, ...extra,
});
function fixture(value: V3RunStatus | null = status()): TimeStickCockpitProps['lab'] {
  const action = vi.fn(async (operation: () => Promise<void>) => operation());
  return {
    mode: 'hardware', config: defaultConfig(), activeConfig: null, running: false, runId: 7, samples: [], busy: false,
    snapshot: { capturedAt: '', wiredPath: 'satisfied', wiredInterfaces: ['en7'], interfaces: [
      { name: 'en7', type: 'wired', isUp: true, isRunning: true, addresses: ['169.254.2.2', 'fe80::1'] },
    ] }, message: null, changeMode: vi.fn(), start: vi.fn().mockResolvedValue(undefined), stop: vi.fn(), action,
    setReference: vi.fn(), injectPhase: vi.fn(), hardware: {
      status: value, running: value?.running ?? false, canStart: true, errors: [], busy: false, available: true,
      serviceProtocol: 'v1', draft: { ...defaultHardwareDraft(), interfaceName: 'en7', localIPv4: '169.254.2.2' },
      identify: vi.fn().mockResolvedValue(undefined), selectInterface: vi.fn(),
      management: null, error: null, samples: [{ seconds: 0, offsetNs: 25, pathDelayNs: 240, correctionPpb: -16, state: 'acquiring', accepted: true }],
      action, start: vi.fn().mockResolvedValue(undefined), stop: vi.fn().mockResolvedValue(undefined),
      exportRun: vi.fn().mockResolvedValue({ fileName: 'actual.json', json: '{"raw":"unchanged"}' }),
    },
  } as unknown as TimeStickCockpitProps['lab'];
}
const render = (lab = fixture(), fullScreen = false, toggle = vi.fn()) =>
  renderToStaticMarkup(createElement(TimeStickCockpit, { lab, fullScreen, onToggleFullScreen: toggle }));
const button = (name: string) => host.controls.find((value) => value.label === name)!;

beforeEach(() => { host.controls = []; host.layouts = []; host.width = 1200; host.fontScale = 1; vi.clearAllMocks(); });

describe('Shared PTP dashboard', () => {
  it('uses the shared light canvas and legible semantic colors for the diagram and controls', () => {
    const markup = render();
    expect(host.layouts).toContainEqual(expect.objectContaining({ backgroundColor: palette.canvas }));
    expect(host.layouts).toContainEqual(expect.objectContaining({ backgroundColor: palette.surface }));
    expect(markup).toContain(`fill="${palette.surface}"`);
    expect(markup).toContain(`stroke="${palette.teal}"`);
    expect(markup).toContain(`stroke="${palette.burgundy}"`);
    const lesson = renderToStaticMarkup(createElement(CockpitDiagram, { exchange: buildHardwareCockpit(status()).exchange, source: 'hardware', phase: 1 }));
    expect(lesson).toContain(`stroke="${palette.navy}"`);
    const luminance = (hex: string) => {
      const channels = [1, 3, 5].map(index => parseInt(hex.slice(index, index + 2), 16) / 255)
        .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
      return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722;
    };
    for (const [foreground, background] of [[cockpitColors.ink, cockpitColors.panel], [cockpitColors.muted, cockpitColors.canvas],
      [cockpitColors.white, cockpitColors.teal], [cockpitColors.danger, cockpitColors.paleDanger],
      [cockpitColors.teal, cockpitColors.selected], [cockpitColors.amber, cockpitColors.panel]]) {
      const a = luminance(foreground), b = luminance(background);
      expect((Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)).toBeGreaterThanOrEqual(4.5);
    }
  });
  it('renders exact large timestamps and provenance without fabricating message times or lock', () => {
    const markup = render();
    for (const timestamp of [point().t1, point().t2, point().t3, point().t4]) expect(markup).toContain(timestamp);
    expect(markup).toContain('Generation 3 · Sync 65535 · Delay 17 · Cookie 42');
    expect(markup).toContain('Follow_Up');
    expect(markup).toContain('Follow_Up moves only for an observed Follow_Up message');
    expect(markup).toContain('event-retrieval completion times, not physical arrival times');
    expect(markup).toContain('arrows do not prove sample acceptance');
    expect(markup).toContain('Delay_Resp carries T4');
    expect(markup).toContain('Local hardware RX');
    expect(markup).toContain('Reference-reported');
    expect(markup).toContain('the two axes do not share a time scale');
    expect(markup).toContain('Measured timestamps do not by themselves establish clock lock or timing accuracy');
    expect(markup).toContain('-16 ppb');
  });

  it('keeps the last measured correction historical after verified frequency restoration', () => {
    const lab = fixture(status([point({ acknowledgedCorrectionPPB: 100000 })], {
      frequencyRestoration: 'verified', restorationExplanation: 'The service acknowledged the original frequency and verified its hardware addend.',
    }));
    const markup = render(lab);
    expect(markup).toContain('Last measurement correction');
    expect(markup).toContain('Acknowledged for this measurement');
    expect(markup).toContain('100,000 ppb');
    expect(markup).toContain(lab.hardware.status!.restorationExplanation);
    expect(markup).not.toContain('Current frequency');
    expect(markup).not.toContain('<span>0 ppb</span>');
    const uncertain = render(fixture(status([point({ acknowledgedCorrectionPPB: 100000 })], {
      frequencyRestoration: 'unverified', restorationExplanation: 'Original frequency restoration was not verified.',
    })));
    expect(uncertain).toContain('Original frequency restoration was not verified.');
    expect(uncertain).not.toContain('Final zero was acknowledged.');
  });

  it('opens and toggles full screen using the same controller without starting any work', () => {
    const lab = fixture(), toggle = vi.fn(); render(lab, false, toggle);
    expect(lab.action).not.toHaveBeenCalled(); expect(lab.hardware.start).not.toHaveBeenCalled();
    button('Full screen').onPress(); expect(toggle).toHaveBeenCalledOnce();
    expect(lab.hardware.stop).not.toHaveBeenCalled(); expect(lab.stop).not.toHaveBeenCalled();
    host.controls = []; render(lab, true, toggle); expect(button('Exit full screen')).toBeDefined();
  });

  it('uses shared hardware admission gates and preserves explicit start and stop actions', async () => {
    const lab = fixture(); lab.hardware.canStart = false; render(lab);
    expect(button('Start follower').disabled).toBe(true);
    host.controls = []; lab.hardware.canStart = true; lab.hardware.errors = ['Bad IPv4']; render(lab);
    expect(button('Start follower').disabled).toBe(true);
    host.controls = []; lab.hardware.errors = []; render(lab); button('Start follower').onPress();
    expect(lab.hardware.action).toHaveBeenCalledWith(lab.hardware.start);
    expect(lab.hardware.start).toHaveBeenCalledOnce();
    host.controls = []; lab.hardware.running = true; lab.hardware.status = status([], { running: true, state: 'running' }); render(lab);
    expect(button('Dashboard mode: Simulation').disabled).toBe(true);
    button('Stop hardware run').onPress(); expect(lab.hardware.action).toHaveBeenCalledWith(lab.hardware.stop);
    host.controls = []; lab.hardware.status.state = 'stopping'; render(lab);
    expect(button('Stopping…').disabled).toBe(true);
  });

  it('identifies through the shared hardware action in both header layouts without starting or selecting anything', () => {
    for (const fullScreen of [false, true]) {
      host.controls = []; host.width = fullScreen ? 352 : 1200;
      const lab = fixture(null); lab.hardware.canStart = false; lab.hardware.errors = ['Enter the master clock identity'];
      const markup = render(lab, fullScreen);
      expect(markup).toContain('Interface: en7 · IPv4: 169.254.2.2'); expect(markup).not.toContain('fe80::1');
      expect(button('Identify').disabled).toBe(false); expect(button('Start follower').disabled).toBe(true);
      expect(host.controls.findIndex(value => value.label === 'Identify')).toBeLessThan(host.controls.findIndex(value => value.label === 'Start follower'));
      expect(lab.hardware.identify).not.toHaveBeenCalled();
      button('Identify').onPress();
      expect(lab.hardware.action).toHaveBeenCalledWith(lab.hardware.identify);
      expect(lab.hardware.identify).toHaveBeenCalledOnce();
      expect(lab.hardware.start).not.toHaveBeenCalled(); expect(lab.hardware.selectInterface).not.toHaveBeenCalled();
      expect(lab.changeMode).not.toHaveBeenCalled();
    }
  });

  it('keeps Identify blocked for busy, running, unavailable, missing or unusable selected interfaces', () => {
    const changes: ((lab: TimeStickCockpitProps['lab']) => void)[] = [
      lab => { lab.busy = true; }, lab => { lab.hardware.busy = true; },
      lab => { lab.hardware.running = true; }, lab => { lab.hardware.available = false; },
      lab => { lab.hardware.draft.interfaceName = ''; }, lab => { lab.hardware.draft.interfaceName = 'en8'; },
      lab => { lab.snapshot = null; }, lab => { lab.snapshot!.interfaces[0].isUp = false; },
      lab => { lab.snapshot!.interfaces[0].isRunning = false; }, lab => { lab.snapshot!.interfaces[0].type = 'wifi'; },
      lab => { lab.snapshot!.interfaces[0].addresses = ['fe80::1', '0.0.0.0', '169.254.254.1']; },
    ];
    for (const change of changes) {
      host.controls = []; const lab = fixture(null); change(lab); render(lab);
      expect(button('Identify').disabled).toBe(true); button('Identify').onPress();
      expect(lab.hardware.action).not.toHaveBeenCalled(); expect(lab.hardware.identify).not.toHaveBeenCalled();
    }
  });

  it('offers existing Controls for missing selections and waits for a real address after reconnect', () => {
    const lab = fixture(null); lab.hardware.draft.interfaceName = '';
    const empty = render(lab, true);
    expect(empty).toContain('Interface: None selected'); expect(empty).toContain('Open Controls to choose your Time Stick interface');
    expect(button('Controls').disabled).toBe(false); expect(button('Identify').disabled).toBe(true);
    host.controls = []; lab.hardware.draft.interfaceName = 'en7'; lab.snapshot!.interfaces[0].addresses = ['fe80::1'];
    expect(render(lab, true)).toContain('Waiting for an IPv4 address'); expect(button('Identify').disabled).toBe(true);
    host.controls = []; lab.snapshot!.interfaces[0].addresses.push('169.254.2.2'); render(lab, true);
    expect(button('Identify').disabled).toBe(false); expect(lab.hardware.identify).not.toHaveBeenCalled();
  });

  it('requires the v2 source draft to belong to the selected interface, without applying that gate to v1 Identify', () => {
    const lab = fixture(null); lab.hardware.serviceProtocol = 'v2'; lab.hardware.draft.localIPv4 = '169.254.2.9';
    const markup = render(lab);
    expect(markup).toContain('V2 source draft: 169.254.2.9'); expect(button('Identify').disabled).toBe(true);
    host.controls = []; lab.hardware.draft.localIPv4 = '169.254.2.2'; render(lab);
    expect(button('Identify').disabled).toBe(false);
    host.controls = []; lab.hardware.serviceProtocol = 'v1'; lab.hardware.draft.localIPv4 = ''; render(lab);
    expect(button('Identify').disabled).toBe(false);
  });

  it('does not let Identify bypass the full-capability Start gate or appear in simulation', () => {
    const lab = fixture(null);
    for (const capabilities of [1, 7, 15, 31]) {
      host.controls = []; lab.hardware.canStart = v3Capabilities(capabilities).follower; render(lab);
      expect(button('Start follower').disabled).toBe(capabilities !== 31);
      expect(button('Identify').disabled).toBe(false);
    }
    host.controls = []; lab.mode = 'simulation'; render(lab);
    expect(button('Identify')).toBeUndefined(); expect(button('Start simulation')).toBeDefined();
    expect(lab.hardware.identify).not.toHaveBeenCalled();
  });

  it('retains failed cleanup explanation and exports the unchanged raw run', async () => {
    const lab = fixture(status([], { state: 'failed', error: 'STOP failed', frequencyRestoration: 'unverified',
      restorationExplanation: 'Frequency restoration remains unverified.', measuredControlRunCompleted: false }));
    const markup = render(lab);
    expect(markup).toContain('STOP failed'); expect(markup).toContain('Frequency restoration remains unverified.');
    button('Export raw run').onPress(); await Promise.resolve(); await Promise.resolve();
    expect(host.exportFile).toHaveBeenCalledWith('actual.json', '{"raw":"unchanged"}');
    expect(host.telemetry.mock.calls[0][0].samples).toBe(lab.hardware.samples);
    expect(host.telemetry.mock.calls[0][0].source).toBe('hardware');
  });

  it('shows no traces for READY, packet diagnostics or invalid timestamp records', () => {
    for (const value of [null, status([point()], { kind: 'packet_diagnostic' }), status([point({ t4: '' })])]) {
      const markup = render(fixture(value));
      expect(markup).toContain('No accepted timestamp quartet');
      expect(markup).toContain('No packet traces are drawn');
      expect(markup).not.toContain('Follow_Up');
      expect(markup).not.toContain(point().t1);
      expect(button('Freeze exchange').disabled).toBe(true);
      expect(button('Step through').disabled).toBe(true);
      host.controls = [];
    }
  });

  it('does not replace a missing hardware correction acknowledgement with zero', () => {
    const markup = render(fixture(status([point({ acknowledgedCorrectionPPB: undefined })])));
    expect(markup).toContain('Acknowledged for this measurement'); expect(markup).toContain('Not recorded');
    expect(markup).not.toContain('0 ppb');
  });

  it('keeps unresolved v2 STOP and restart requirements visible with Controls closed', () => {
    const lab = fixture();
    lab.hardware.lifecycleStatus = { serviceRestartRequired: true, disconnectStop: { requested: true,
      serviceReportedReady: false, error: 'Lost STOP reply', independentHardwareRestorationVerified: false } } as NonNullable<typeof lab.hardware.lifecycleStatus>;
    const markup = render(lab);
    expect(markup).toContain('STOP remains unresolved');
    expect(markup).toContain('The timing service must restart');
    expect(button('Controls')).toBeDefined();
  });

  it('keeps simulation construction and commands explicitly separate from hardware', () => {
    const lab = fixture(); lab.mode = 'simulation'; lab.running = true;
    lab.samples = [{ seconds: 4, offsetNs: 25.25, pathDelayNs: 200.75, correctionPpb: -7,
      accepted: true, state: 'acquiring', reference: true, trueOffsetNs: 25, ppsActive: false } as TimingSample];
    const markup = render(lab);
    expect(markup).toContain('VISUAL REP. · SIMULATION'); expect(markup).toContain('Visual Rep.');
    expect(markup).toContain('arbitrary epoch and a 1 ms turnaround');
    expect(markup).toContain('No packets or service acknowledgements were observed');
    expect(markup).not.toContain('Local hardware RX'); expect(markup).not.toContain(point().t1);
    expect(markup).not.toContain('Generation null'); expect(markup).toContain('25.25 ns');
    expect(host.telemetry.mock.calls[0][0].samples).toBe(lab.samples);
    expect(host.telemetry.mock.calls[0][0].source).toBe('simulation');
    button('Stop simulation').onPress(); expect(lab.stop).toHaveBeenCalledOnce();
    expect(lab.hardware.stop).not.toHaveBeenCalled();
  });

  it('keeps all timestamp values accessible at phone width and large text', () => {
    host.width = 390; host.fontScale = 1.8;
    const markup = render();
    for (const key of ['t1', 't2', 't3', 't4'] as const) expect(markup).toContain(point()[key]);
    expect(markup).toContain('Freeze exchange'); expect(markup).toContain('Full screen');
    expect(host.layouts.some((style) => Array.isArray(style) && style.some((item) => item?.flexDirection === 'row' && item?.alignItems === 'flex-start'))).toBe(false);
    host.layouts = []; host.width = 1600; host.fontScale = 1; render();
    expect(host.layouts.some((style) => Array.isArray(style) && style.some((item) => item?.flexDirection === 'row' && item?.alignItems === 'flex-start'))).toBe(true);
  });

  it('keeps diagram and timestamp cards safe when used independently without a quartet', () => {
    expect(renderToStaticMarkup(createElement(CockpitDiagram, { exchange: null, source: 'hardware' }))).not.toContain('Sync</text>');
    const markup = renderToStaticMarkup(createElement(CockpitTimestamps, { exchange: null, source: 'hardware' }));
    expect(markup.match(/Not recorded/g)).toHaveLength(4);
    const exchange = buildHardwareCockpit(status()).exchange;
    expect(renderToStaticMarkup(createElement(CockpitTimestamps, { exchange, source: 'hardware' }))).toContain(point().t3);
  });

  it('renders an observed message before any quartet without inventing other messages or timestamps', () => {
    const markup = renderToStaticMarkup(createElement(CockpitDiagram, { exchange: null, source: 'hardware', messages: [{
      id: 'rx-7', kind: 'followUp', direction: 'referenceToFollower', observedMonotonicNanoseconds: '9007199254740993000',
      clockDomain: 'host_monotonic_nanoseconds', timeMeaning: 'event_retrieval_completion',
    }] }));
    expect(markup).toContain('Observed messages available without a completed timestamp quartet');
    expect(markup).toContain('>Follow_Up</text>'); expect(markup).toContain('>Two-step only</text>');
    for (const absent of ['Sync', 'Delay_Req', 'Delay_Resp', 'T1', 'T2', 'T3', 'T4']) expect(markup).not.toContain(`>${absent}</text>`);
    for (const timestamp of [point().t1, point().t2, point().t3, point().t4]) expect(markup).not.toContain(timestamp);
  });

  it('rotates each label and its background together, including the conditional subtitle, at phone width', () => {
    host.width = 352;
    const markup = renderToStaticMarkup(createElement(CockpitDiagram, { exchange: buildHardwareCockpit(status()).exchange, source: 'simulation' }));
    const labels = [...markup.matchAll(/<g transform="rotate\(([-\d.]+) [^)]+\)">([\s\S]*?)<\/g>/g)];
    expect(labels).toHaveLength(4);
    for (const [index, match] of labels.entries()) {
      const angle = Number(match[1]);
      expect(Math.abs(angle)).toBeGreaterThan(0); expect(Math.abs(angle)).toBeLessThan(90);
      expect(match[2]).toContain('<rect ');
      expect(match[2]).toContain(`>${['Sync', 'Follow_Up', 'Delay_Req', 'Delay_Resp'][index]}</text>`);
      if (index === 1) expect(match[2]).toContain('>Two-step only</text>');
      expect(angle < 0).toBe(index === 2);
    }
  });

  it('does not draw an unobserved hardware Follow_Up merely because a quartet exists', () => {
    const exchange = buildHardwareCockpit(status()).exchange;
    const normal = renderToStaticMarkup(createElement(CockpitDiagram, { exchange, source: 'hardware' }));
    expect(normal).not.toContain('>Follow_Up</text>'); expect(normal).toContain('>Sync</text>');
    const lesson = renderToStaticMarkup(createElement(CockpitDiagram, { exchange, source: 'hardware', phase: 1 }));
    expect(lesson).toContain('>Follow_Up</text>'); expect(lesson).toContain('>Two-step only</text>');
  });

  it('steps through a frozen quartet with explicit teaching labels and no invented receipt time', () => {
    const callbacks = { onStep: vi.fn(), onNext: vi.fn(), onReplay: vi.fn(), onOverview: vi.fn() };
    const exchange = buildHardwareCockpit(status()).exchange;
    for (const phase of [0, 1, 2, 3] as const) {
      host.controls = [];
      const lesson = renderToStaticMarkup(createElement(CockpitLesson, { phase, available: true, ...callbacks }));
      const diagram = renderToStaticMarkup(createElement(CockpitDiagram, { exchange, source: 'hardware', phase }));
      expect(lesson).toContain(`${phase + 1} / 4`);
      expect(lesson).toContain('schematic, not recorded packet-arrival timing');
      expect(button('Next message').disabled).toBe(phase === 3);
      expect(diagram).toContain('opacity="0.18"');
      expect(diagram).toContain(point().t1);
      if (phase === 1) expect(lesson).toContain('does not establish that this message was observed');
      if (phase === 3) expect(lesson).toContain('instead of recomputing it from incomplete evidence');
    }
    button('Restart steps').onPress(); expect(callbacks.onReplay).toHaveBeenCalledOnce();
    expect(callbacks.onStep).not.toHaveBeenCalled();
    host.controls = [];
    renderToStaticMarkup(createElement(CockpitLesson, { phase: null, available: true, ...callbacks }));
    button('Step through').onPress(); expect(callbacks.onStep).toHaveBeenCalledOnce();
  });
});
