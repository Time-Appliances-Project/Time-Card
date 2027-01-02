import { recordedAppServoRuns } from "../../../../../packages/timestick-client/app-servo";
import type { MIDITimingStatus } from './native';
import type { CockpitExchange } from './cockpit-data';
import { followerSamples, midiStamp, timingExchanges, validTimingExchange } from '../../../../../packages/timestick-client/measurements';
import { validGrandmasterRecord } from '../../../../../packages/timestick-client/gm-wire';

export { midiStamp };

export function midiDashboard(status: MIDITimingStatus | null) {
  const rows = timingExchanges(status?.exchanges);
  const latest = rows.at(-1);
  const live = status?.receiving === true && status.records.at(-1)?.kind === 'exchange' &&
    (!status.control || ['PI', 'AppServo'].includes(status.control.profile) && status.records.at(-1)?.generation === status.control.generation) &&
    status.lastMeasurementAgeSeconds !== undefined && status.lastMeasurementAgeSeconds >= 0 && status.lastMeasurementAgeSeconds < 2;
  const samples = followerSamples(rows);
  const exchange: CockpitExchange | null = latest ? { provenance: 'native_completed_exchange', generation: latest.generation,
    syncSequence: latest.syncSequence!, delaySequence: latest.delaySequence!, cookie: null,
    hostMonotonicNanoseconds: latest.receivedMonotonicNanoseconds ?? null, relativeSeconds: latest.relativeSeconds!,
    offsetNanoseconds: latest.offsetNanoseconds!, meanPathDelayNanoseconds: latest.meanPathDelayNanoseconds!,
    acknowledgedCorrectionPPB: latest.acknowledgedCorrectionPPB!, t1: midiStamp(latest.t1)!, t2: midiStamp(latest.t2)!,
    t3: midiStamp(latest.t3)!, t4: midiStamp(latest.t4)! } : null;
  return { rows, samples, exchange, live, latest };
}

function savedRetention(totalValue: unknown, omittedValue: unknown, retained: number) {
  const count = (value: unknown, fallback: number, minimum: number) => {
    if (value === undefined) return fallback;
    if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < minimum) throw new Error('Invalid saved run retention counts.');
    return value;
  };
  const total = count(totalValue, retained, retained);
  // Older dual-role exports counted ring eviction but not export trimming.
  const omitted = Math.max(count(omittedValue, 0, 0), total - retained);
  if (!Number.isSafeInteger(retained + omitted)) throw new Error('Invalid saved run retention counts.');
  return { total: Math.max(total, retained + omitted), omitted };
}

export function savedMIDIDashboard(json: string): MIDITimingStatus {
  if (json.length > 16 * 1024 * 1024) throw new Error('Saved run is too large.');
  const value: unknown = JSON.parse(json);
  if (!value || typeof value !== 'object') throw new Error('Invalid saved run.');
  const report = value as Record<string, unknown>;
  if (report.schemaVersion === 1 && report.source === 'hardware' && ['HardwareGM', 'DualRole'].includes(report.firmwareRole as string) && typeof report.sessionID === 'string') {
    if (!Array.isArray(report.grandmasterRecords) || report.grandmasterRecords.length > 12000 || !report.grandmasterRecords.every(validGrandmasterRecord) ||
      !report.grandmasterRecords.every(row => row.hardwareTimestampClaims)) throw new Error('This report does not contain valid grandmaster hardware timestamps.');
    const follower = report.firmwareRole === 'DualRole' ? report.samples : [];
    if (!Array.isArray(follower) || follower.length + report.grandmasterRecords.length > 12000 || !follower.every(row => validTimingExchange(row))) throw new Error('This report does not contain valid follower measurements.');
    const rows = report.grandmasterRecords.slice(-600);
    const followerRetention = savedRetention(report.uniqueExchanges, report.droppedExchanges, follower.length);
    const gm = report.grandmaster && typeof report.grandmaster === 'object' ? report.grandmaster as Record<string, unknown> : {};
    const gmTotal = report.uniqueGrandmasterSnapshots === undefined ? gm.uniqueSnapshots : report.uniqueGrandmasterSnapshots;
    const gmRetention = savedRetention(gmTotal, gm.droppedSnapshots, report.grandmasterRecords.length);
    return { appServoRuns: recordedAppServoRuns(report.appServoRuns), sessionID: report.sessionID, connected: false, receiving: false, frames: 0, records: [], commandsSupported: false,
      recordedRoles: [...(follower.length ? ['follower' as const] : []), ...(rows.length ? ['grandmaster' as const] : [])],
      exchanges: follower.slice(-600), uniqueExchanges: followerRetention.total, droppedExchanges: followerRetention.omitted,
      grandmaster: { snapshots: rows, latest: rows.at(-1), uniqueSnapshots: gmRetention.total, repeatedSnapshots: 0, droppedSnapshots: gmRetention.omitted } };
  }
  if (report.schemaVersion !== 1 || report.source !== 'hardware' || typeof report.sessionID !== 'string' ||
      !Array.isArray(report.samples) || report.samples.length > 12000 || !report.samples.every(row => validTimingExchange(row))) {
    throw new Error('This report does not contain valid hardware measurements.');
  }
  const retention = savedRetention(report.uniqueExchanges, report.droppedExchanges, report.samples.length);
  return { appServoRuns: recordedAppServoRuns(report.appServoRuns), sessionID: report.sessionID, connected: false, receiving: false, frames: 0, records: [],
    commandsSupported: false, exchanges: report.samples.slice(-600), uniqueExchanges: retention.total, droppedExchanges: retention.omitted };
}
