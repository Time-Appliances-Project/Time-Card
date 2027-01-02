import { createElement, type ReactNode } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { TelemetrySample } from '../../../../packages/timing-lab/telemetry';
import { palette } from '../../src/theme/tokens';

const viewport = vi.hoisted(() => ({ width: 1200, height: 800, scale: 1, fontScale: 1, styles: [] as unknown[] }));

// Render the real dashboard and SVG geometry without a native host or device.
vi.mock('react-native', async () => {
  const { createElement } = await import('react');
  const node = ({ children, accessibilityLabel, accessibilityRole, style }: {
    children?: ReactNode; accessibilityLabel?: string; accessibilityRole?: string; style?: unknown;
  }) => {
    viewport.styles.push(style);
    return createElement('div', { 'aria-label': accessibilityLabel,
      role: accessibilityRole === 'adjustable' ? 'slider' : accessibilityRole }, children);
  };
  return { View: node, Pressable: node, StyleSheet: { create: (value: unknown) => value },
    useWindowDimensions: () => viewport };
});
vi.mock('react-native-svg', () => ({ default: 'svg', Circle: 'circle', Defs: 'defs', G: 'g',
  Line: 'line', LinearGradient: 'linearGradient', Path: 'path', Polyline: 'polyline', Rect: 'rect',
  Stop: 'stop', Text: 'text' }));
vi.mock('@/components/text', async () => {
  const { createElement } = await import('react');
  return { Text: ({ children, style }: { children?: ReactNode; style?: unknown }) => {
    viewport.styles.push(style); return createElement('span', null, children);
  } };
});
vi.mock('@/components/forms', async () => {
  const { createElement } = await import('react');
  return { ActionButton: ({ label }: { label: string }) => createElement('button', null, label) };
});
vi.mock('../../src/features/timestick/components', async () => {
  const { createElement } = await import('react');
  return {
    labStyles: {}, ns: (n: number | null | undefined) => n == null ? 'No sample' : `${n} ns`,
    Choices: ({ label }: { label: string }) => createElement('fieldset', null, createElement('legend', null, label)),
    Panel: ({ title, detail, children }: { title: string; detail?: string; children?: ReactNode }) =>
      createElement('section', null, createElement('h2', null, title), detail, children),
    Metric: ({ label, value }: { label: string; value: string }) => createElement('p', null, `${label}: ${value}`),
  };
});

const { TelemetryDashboard } = await import('../../src/features/timestick/telemetry-dashboard');
const sample = (seconds: number, accepted = true): TelemetrySample => ({ seconds, accepted,
  offsetNs: 12, pathDelayNs: 240, correctionPpb: -7, state: 'acquiring' });
const render = (samples: TelemetrySample[], source: 'hardware' | 'simulation' = 'hardware') =>
  renderToStaticMarkup(createElement(TelemetryDashboard, { samples, source, running: true, lockThresholdNs: 0 }));
const graphs = (markup: string) => [...markup.matchAll(/aria-label="([^"]+ graph\.[^"]*)"/g)].map((m) => m[1]);

beforeEach(() => { viewport.width = 1200; viewport.fontScale = 1; viewport.styles = []; });

describe('Responsive telemetry monitor', () => {
  it('renders all traces, axes and selected markers on the shared light surface with legible captions', () => {
    const markup = render([sample(0), sample(1)]);
    expect(viewport.styles).toContainEqual(expect.objectContaining({ backgroundColor: palette.surface, borderColor: palette.line }));
    for (const color of [palette.teal, palette.navy, palette.burgundy]) {
      expect(markup).toContain(`stroke="${color}"`);
      expect(markup).toContain(`fill="${color}" stroke="${palette.surface}"`);
    }
    const labels = [...markup.matchAll(/<text[^>]*fill="([^"]+)"/g)].map(value => value[1]);
    expect(labels.length).toBeGreaterThan(6); expect(new Set(labels)).toEqual(new Set([palette.muted]));
    expect(markup).toContain('Offset distribution'); expect(markup).toContain('Selected 12 ns.');
    viewport.width = 390; render([sample(0)]);
    expect(viewport.styles.flat()).toContainEqual(expect.objectContaining({ backgroundColor: palette.paleMint }));
    const luminance = (hex: string) => {
      const channels = [1, 3, 5].map(index => parseInt(hex.slice(index, index + 2), 16) / 255)
        .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
      return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722;
    };
    for (const [foreground, background] of [[palette.muted, palette.surface], [palette.ink, palette.canvas],
      [palette.teal, palette.paleMint], [palette.teal, palette.surface], [palette.navy, palette.surface], [palette.burgundy, palette.surface]]) {
      const a = luminance(foreground), b = luminance(background);
      expect((Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)).toBeGreaterThanOrEqual(4.5);
    }
  });
  it('shows all three actual measurements together with one pause and window control', () => {
    const markup = render([sample(0), sample(1)]);
    expect(graphs(markup)).toEqual([
      'hardware Offset graph. 2 samples. Selected 12 ns.',
      'hardware Path delay graph. 2 samples. Selected 240 ns.',
      'hardware Frequency graph. 2 samples. Selected -7 ppb.',
    ]);
    expect(markup.match(/Pause graph without stopping the servo/g)).toHaveLength(1);
    expect(markup.match(/Visible time window/g)).toHaveLength(1);
    expect(markup).toContain('HARDWARE MEASUREMENTS');
    expect(markup).toContain('Servo lock, synchronization and timing accuracy have not been verified.');
    expect(markup).toContain('Locked sample coverage: Not evaluated');
  });

  it('retains one compact chart and all metric choices on phone and narrow windows', () => {
    for (const width of [390, 800]) {
      viewport.width = width;
      const markup = render([sample(1)]);
      expect(graphs(markup)).toEqual(['hardware Offset graph. 1 samples. Selected 12 ns.']);
      expect(markup).toContain('Path delay');
      expect(markup).toContain('Frequency');
    }
  });

  it('uses the compact chart when large text needs more horizontal space', () => {
    viewport.fontScale = 1.5;
    expect(graphs(render([sample(1)]))).toHaveLength(1);
    viewport.width = 1700;
    expect(graphs(render([sample(1)]))).toHaveLength(3);
  });

  it('applies one elapsed-time window to every graph and excludes warm-up from statistics', () => {
    const markup = render([{ ...sample(0), offsetNs: 999999 }, sample(200), sample(201)]);
    expect(graphs(markup).every((label) => label.includes('2 samples.'))).toBe(true);
    expect(markup).toContain('2 accepted offsets');
    expect(markup).toContain('Offset RMS: 12 ns');
    expect(markup).not.toContain('999999');
  });

  it('retains the acquisition trace while using the recorded lock boundary for the statistics and histogram', () => {
    const markup = renderToStaticMarkup(createElement(TelemetryDashboard, {
      samples: [{ ...sample(0), offsetNs: 162000 }, sample(15), sample(16)],
      source: 'hardware', running: true, lockThresholdNs: 0, reportsLock: true, recordedLockSeconds: 15,
    }));
    expect(graphs(markup).every((label) => label.includes('3 samples.'))).toBe(true);
    expect(markup).toContain('From first reported servo lock.');
    expect(markup).toContain('2 accepted offsets');
    expect(markup).toContain('Offset RMS: 12 ns');
    expect(markup).toContain('hardware offset histogram, 2 accepted samples');
  });

  it('keeps rejected offset and delay empty while showing the retained frequency command', () => {
    const markup = render([sample(30), sample(31, false)]);
    expect(graphs(markup)).toEqual([
      'hardware Offset graph. 2 samples. No current measurement.',
      'hardware Path delay graph. 2 samples. No current measurement.',
      'hardware Frequency graph. 2 samples. Selected -7 ppb.',
    ]);
    expect(markup).toContain('1 accepted offsets');
    expect(markup).toContain('1 missing or rejected');
  });

  it('does not fabricate empty hardware values and labels synthetic runs separately', () => {
    const empty = render([]);
    expect(graphs(empty)).toHaveLength(3);
    expect(graphs(empty).every((label) => label.includes('No current measurement.'))).toBe(true);
    expect(empty).toContain('No device offset or path delay has been measured yet.');
    const simulation = render([sample(0)], 'simulation');
    expect(simulation).toContain('SIMULATED RUN');
    expect(simulation).toContain('Synthetic samples from the simulation. These are not device measurements.');
    expect(graphs(simulation).every((label) => label.startsWith('simulation '))).toBe(true);
    expect(simulation).not.toContain('HARDWARE MEASUREMENTS');
  });

  it('keeps SVG fills distinct for all three traces', () => {
    const markup = render([sample(0), sample(1)]);
    const gradients = [...markup.matchAll(/<linearGradient id="([^"]+)"/g)].map((m) => m[1]);
    const fills = [...markup.matchAll(/fill="url\(#([^)]*)\)"/g)].map((m) => m[1]);
    expect(new Set(gradients).size).toBe(3);
    expect(fills).toEqual(gradients);
  });
});
