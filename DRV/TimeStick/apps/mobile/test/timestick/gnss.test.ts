import { describe, expect, it } from 'vitest';
import { GNSSMonitor, parseGNSSSentence, type GNSSChunk, type GNSSSnapshot } from '../../src/features/timestick/gnss';

function sentence(payload: string) {
  const checksum = [...payload].reduce((value, c) => value ^ c.charCodeAt(0), 0).toString(16).padStart(2, '0').toUpperCase();
  return `$${payload}*${checksum}\r\n`;
}
const gga = '$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47\r\n';
function chunks(text: string, first = 1, time = 1000): GNSSChunk[] {
  const bytes = Buffer.from(text), result: GNSSChunk[] = [];
  for (let offset = 0; offset < bytes.length; offset += 31) result.push({ sequence: first + result.length,
    deviceSequence: first + result.length, bytesBase64: bytes.subarray(offset, offset + 31).toString('base64'),
    receivedMonotonicMilliseconds: time, discontinuity: false });
  return result;
}
function status(data: GNSSChunk[], patch: Partial<GNSSSnapshot> = {}): GNSSSnapshot {
  return { availability: 'available', active: true, supportedBaudRates: [9600], baudRate: 9600, framing: '8N1',
    statusAgeSeconds: 0, lastRXAgeSeconds: 0, rxBytes: 80, droppedBytes: 0, clientDroppedBytes: 0,
    overflow: false, sessionID: 'one', generation: 1, mac: 'cc:47:92:00:0f:52', chunks: data, mayOwnRX: true, ...patch };
}
describe('GNSS receive view', () => {
  it('assembles split GGA with validated checksum, units and hemisphere', () => {
    const monitor = new GNSSMonitor(), data = chunks(gga);
    expect(monitor.update(status(data.slice(0, 1))).position).toBeNull();
    const report = monitor.update(status(data));
    expect(report.live).toBe(true); expect(report.position?.utc).toBe('12:35:19');
    expect(report.position?.latitude).toBeCloseTo(48.1173); expect(report.position?.longitude).toBeCloseTo(11.5166667);
    expect(report.position?.altitudeMeters).toBe(545.4); expect(report.position?.satellites).toBe(8);
    expect(monitor.update(status(data)).validSentences).toBe(1);
  });
  it('rejects checksum failure and impossible coordinates without producing a fix', () => {
    expect(parseGNSSSentence(gga.trim().replace('*47', '*00')).checksum).toBe(false);
    const bad = sentence('GNGGA,123519,9060.000,N,18100.000,E,1,08,0.9,545.4,M,46.9,M,,');
    expect(parseGNSSSentence(bad.trim()).position?.valid).toBe(false);
    const south = sentence('GNRMC,123519,A,4807.038,S,01131.000,W,0,0,281026,,,A');
    expect(parseGNSSSentence(south.trim()).position?.latitude).toBeCloseTo(-48.1173);
  });
  it('clears a previous fix on no-fix messages even with empty time and coordinate fields', () => {
    const monitor = new GNSSMonitor(), data = chunks(gga);
    monitor.update(status(data));
    const lost = chunks(sentence('GNGGA,,,,,,0,00,99.99,,,,,,'), data.length + 1, 2000);
    const report = monitor.update(status([...data, ...lost]));
    expect(report.position?.valid).toBe(false); expect(report.position?.latitude).toBeUndefined();
    const voidRMC = parseGNSSSentence(sentence('GNRMC,,V,,,,,,,281026,,,N').trim());
    expect(voidRMC.position?.valid).toBe(false);
  });
  it('never presents stale, stopped or unsupported records as live', () => {
    const monitor = new GNSSMonitor(), data = chunks(gga);
    expect(monitor.update(status(data, { lastRXAgeSeconds: 5 })).live).toBe(false);
    expect(monitor.update(status(data, { statusAgeSeconds: 3 })).live).toBe(false);
    expect(monitor.update(status(data, { active: false })).live).toBe(false);
    expect(monitor.update(status(data, { availability: 'unsupported' })).live).toBe(false);
  });
  it('discards partial messages across lost chunks, overflow and receiver restarts', () => {
    const monitor = new GNSSMonitor(), data = chunks(gga);
    monitor.update(status(data.slice(0, 1)));
    expect(monitor.update(status(data.slice(2))).position).toBeNull();
    const fresh = chunks(gga, 8, 3000);
    expect(monitor.update(status(fresh)).position?.valid).toBe(true);
    expect(monitor.update(status(fresh, { droppedBytes: 42 })).position).toBeNull();
    expect(monitor.update(status([], { generation: 2 })).position).toBeNull();
    const split = chunks(gga);
    monitor.update(status(split.slice(0, 1), { generation: 3 }));
    split[1] = { ...split[1], discontinuity: true };
    expect(monitor.update(status(split, { generation: 3 })).position).toBeNull();
  });
  it('bounds memory and escapes binary control bytes for display', () => {
    const monitor = new GNSSMonitor();
    let report = monitor.update(status(chunks('x'.repeat(8000))));
    expect(report.text.length).toBeLessThanOrEqual(2048); expect(report.hex.length).toBeLessThanOrEqual(6143);
    report = monitor.update(status(chunks('\x1b[2J\x00\x01', 300)));
    expect(report.text).toContain('\\x1b[2J\\x00\\x01'); expect(report.text).not.toContain('\x1b');
    expect(monitor.update(undefined).text).toBe('');
  });
  it('does not confuse eviction of already-consumed history with missing serial bytes', () => {
    const monitor = new GNSSMonitor(), data = chunks(gga);
    monitor.update(status(data.slice(0, 1)));
    const report = monitor.update(status(data.slice(1), { clientDroppedBytes: 31 }));
    expect(report.position?.valid).toBe(true); expect(report.gaps).toBe(0);
  });
});
