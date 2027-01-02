import { describe, expect, it } from 'vitest';
import { bridgeCapabilities, defaultConfig, diagnosticSummary, parseProfile, validateConfig } from '../../src/features/timestick/model';
import { diagnosticReport } from '../../src/features/timestick/report';

describe('Time Stick profile and capability boundary', () => {
  it('round trips the supported model and servo selections without granting hardware capabilities', () => {
    for (const model of ['timestick-v3'] as const) {
      for (const kind of ['pi', 'linreg', 'kalman', 'adaptive'] as const) {
        const config = defaultConfig(); config.model = model; config.servo.kind = kind;
        expect(parseProfile(JSON.stringify(config))).toEqual(config);
      }
    }
    expect(Object.values(bridgeCapabilities(null))).not.toContain(true);
  });
  it.each([null, [], {}, { version: 2 }, { ...defaultConfig(), pps: null }, { ...defaultConfig(), gnss: [] }])('rejects malformed profile %j', (value) => {
    expect(() => parseProfile(JSON.stringify(value))).toThrow();
  });
  it('rejects dangerous numeric values, invalid enums and cross-field limits', () => {
    const c = defaultConfig(); c.servo.kp = NaN; c.pps.pulseWidthNs = 1e9; c.ptp.domain = 0.5;
    c.servo.outlierNs = 1; c.gnss.constellations = [];
    expect(validateConfig(c)).toHaveLength(5);
    expect(() => parseProfile('x')).toThrow('valid JSON');
    expect(() => parseProfile(' '.repeat(32_769))).toThrow('32 KB');
  });
  it('drops unknown imported fields and copies nested settings', () => {
    const c = defaultConfig();
    const parsed = parseProfile(JSON.stringify({ ...c, tokens: 'private', servo: { ...c.servo, undocumented: 42 } }));
    expect(parsed).toEqual(c); parsed.gnss.constellations.push('BeiDou');
    expect(c.gnss.constellations).not.toContain('BeiDou');
  });
  it('requires each capability bit and never promotes packet I/O into a PTP engine', () => {
    const info = { name: 'Time Stick', chip: 'AX88279A', model: 3, simulated: true, capabilities: 0x8000000f, maximumPpb: 1000, generation: 1 };
    expect(bridgeCapabilities(info)).toEqual({ clockRead: true, frequencyAdjust: true, ppsOutput: true, ppsInput: false, gnss: false, ptpFollower: false, ptpGrandmaster: false });
    expect(bridgeCapabilities({ ...info, capabilities: 1 }).ppsOutput).toBe(false);
  });
});

describe('USB-only diagnostics', () => {
  const snapshot = { capturedAt: '2026-10-20T00:00:00Z', wiredPath: 'unavailable', wiredInterfaces: [],
    interfaces: [{ name: 'en0', isUp: true, isRunning: true, addresses: ['192.0.2.1'] }, { name: 'en9', isUp: true, isRunning: true, addresses: [] }] };
  it('detects an added interface with no IP without claiming device identity', () => {
    expect(diagnosticSummary(snapshot, ['en0'])).toContain('new interface has no IP');
    expect(diagnosticSummary(snapshot, null)).toContain('does not determine');
  });
  it('distinguishes a denied app permission from passive route availability', () => {
    expect(diagnosticSummary({ ...snapshot, wiredPathReason: 'localNetworkDenied' }, ['en0'])).toContain('Enable Local Network');
    expect(diagnosticSummary({ ...snapshot, wiredPathReason: 'notAvailable' }, null)).not.toContain('Enable Local Network');
    expect(diagnosticSummary({ ...snapshot, wiredPath: 'available', wiredPathReason: 'localNetworkDenied' }, null)).toContain('service handshake');
    expect(diagnosticSummary({ ...snapshot, wiredPath: 'checking' }, null)).toContain('Checking');
  });
  it('reports active IPv4 inventory separately from an unavailable wired path', () => {
    const observed = { ...snapshot, interfaces: [
      { name: 'en9', isUp: true, isRunning: true, addresses: ['169.254.215.0'] },
      { name: 'utun3', isUp: true, isRunning: true, addresses: ['10.0.0.1'] },
    ] };
    const summary = diagnosticSummary(observed, null);
    expect(summary).toContain('Active IPv4 candidates: en9.');
    expect(summary).toContain('select the interface explicitly');
    expect(summary).not.toContain('candidates: en9, utun3');
  });
  it('redacts addresses by default while preserving the diagnostic address count', () => {
    const report = diagnosticReport([snapshot], ['en0'], false);
    expect(JSON.stringify(report)).not.toContain('192.0.2.1');
    expect(report.snapshots[0].interfaces[0].addressCount).toBe(1);
    expect(snapshot.interfaces[0].addresses).toEqual(['192.0.2.1']);
    expect(diagnosticReport([snapshot], null, true).snapshots[0].interfaces[0].addresses).toEqual(['192.0.2.1']);
  });
  it('bounds retained export snapshots', () => expect(diagnosticReport(Array(120).fill(snapshot), null, false).snapshots).toHaveLength(100));
});
