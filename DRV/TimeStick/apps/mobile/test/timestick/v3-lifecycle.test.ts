import { describe, expect, it } from 'vitest';
import { lifecycleAvailable, lifecycleCanStart, lifecycleRunView, unresolvedLifecycleStop,
  type LifecycleManagementConnection, type LifecycleRunStatus } from '../../src/features/timestick/v3-lifecycle';
import type { NativeTimeStick } from '../../src/features/timestick/native';
import { v3Telemetry } from '../../src/features/timestick/v3-hardware';

const ready: LifecycleManagementConnection = {
  protocolName: 'TSV3v2', interfaceName: 'en9', localControlIPv4: '169.254.9.84', bootTokenHex: '0000000000000001',
  phase: 0, phaseError: 0, generation: 3, leaseRemainingMilliseconds: 0, runRemainingMilliseconds: 0,
  cookieHighWater: 8, timingInformationAvailable: false, independentHardwareRestorationVerified: false,
};
const status: LifecycleRunStatus = {
  protocol: 'TSV3v2', state: 'ready', stage: 'Service reports READY', connected: true, management: ready,
  serviceRestartRequired: false,
  samples: [], restoration: 'not_required', restorationExplanation: 'No frequency command.',
  controlCompleted: false, hasExport: false, ptpSynchronized: false,
  independentHardwareRestorationVerified: false, timingEvidenceSource: 'last_explicit_run',
};
const goodStop = { requested: true, serviceReportedReady: true, phase: 0,
  independentHardwareRestorationVerified: false as const };

describe('explicit v2 lifecycle hardware path', () => {
  it('does not infer v2 support from the existing v1 module', () => {
    expect(lifecycleAvailable(null)).toBe(false);
    expect(lifecycleAvailable({ v3Connect: () => undefined } as unknown as NativeTimeStick)).toBe(false);
    const names = ['v3LifecycleIdentify', 'v3LifecycleStartFollower', 'v3LifecycleRunStatus',
      'v3LifecycleStopFollower', 'v3LifecycleSuspend', 'v3LifecycleExportRun', 'v3LifecycleDisconnect'];
    const complete = Object.fromEntries(names.map((name) => [name, () => undefined]));
    expect(lifecycleAvailable(complete as unknown as NativeTimeStick)).toBe(true);
    for (const name of names) expect(lifecycleAvailable({ ...complete, [name]: undefined } as unknown as NativeTimeStick)).toBe(false);
  });

  it('READY allows an explicit START only on the identified interface and address', () => {
    expect(lifecycleCanStart(ready, 'en9', '169.254.9.84')).toBe(true);
    expect(lifecycleCanStart(ready, 'en8', '169.254.9.84')).toBe(false);
    expect(lifecycleCanStart(ready, 'en9', '169.254.9.85')).toBe(false);
    expect(lifecycleCanStart(null, 'en9', '169.254.9.84')).toBe(false);
    expect(lifecycleCanStart({ ...ready, phase: 4 } as unknown as LifecycleManagementConnection, 'en9', '169.254.9.84')).toBe(false);
  });

  it('maps management status without fabricating a v1 connection or clock', () => {
    const view = lifecycleRunView(status);
    expect(view.connected).toBe(true);
    expect(view.running).toBe(false);
    expect(view.connection).toBeUndefined(); expect(view.clock).toBeUndefined();
    expect(view.samples).toEqual([]); expect(view.measuredControlRunCompleted).toBe(false);
    expect(view.ptpSynchronized).toBe(false);
  });

  it('retains restart guidance and failed STOP evidence without creating a ready connection', () => {
    const closed: LifecycleRunStatus = { ...status, connected: false, management: undefined,
      serviceRestartRequired: true, state: 'failed', hasExport: true,
      stage: 'V2 connection closed; restart the timing service before reconnecting.',
      disconnectStop: { ...goodStop, serviceReportedReady: false, error: 'STOP timeout' } };
    const view = lifecycleRunView(closed);
    expect(view.connected).toBe(false); expect(view.running).toBe(false);
    expect(view.stage).toBe(closed.stage); expect(view.reportAvailable).toBe(true);
    expect(unresolvedLifecycleStop(closed)).toBe(true);
    expect(lifecycleCanStart(closed.management ?? null, 'en9', '169.254.9.84')).toBe(false);
  });

  it('retains exact measured sample references and relative integer time precision', () => {
    const point = { hostMonotonicNanoseconds: '9007199254740993000', generation: 9, syncSequence: 42,
      delaySequence: 8, cookie: 4, offsetNanoseconds: 7, meanPathDelayNanoseconds: 99,
      t1: '1000.000000001', t2: '1000.000000002', t3: '1000.000000003', t4: '1000.000000004' };
    const points = [point, { ...point, cookie: 5, hostMonotonicNanoseconds: '9007199254740993001', acknowledgedCorrectionPPB: -10 }];
    const view = lifecycleRunView({ ...status, state: 'running', samples: points });
    expect(view.samples).toBe(points);
    expect(view.samples[0].t2).toBe(point.t2);
    const graph = v3Telemetry(view.samples);
    expect(graph[1].seconds).toBe(1e-9);
    expect(graph.map((p) => p.correctionPpb)).toEqual([null, -10]);
    expect(graph.every((p) => p.state === 'acquiring')).toBe(true);
  });

  it('keeps frequency restoration separate from failed STOP and independent cleanup', () => {
    const failed = { ...status, state: 'failed' as const, restoration: 'verified' as const,
      stop: { ...goodStop, serviceReportedReady: false, error: 'STOP timeout' }, hasExport: true };
    expect(unresolvedLifecycleStop(failed)).toBe(true);
    expect(lifecycleRunView(failed).frequencyRestoration).toBe('verified');
    expect(lifecycleRunView(failed).reportAvailable).toBe(true);
    expect(lifecycleRunView(failed).ptpSynchronized).toBe(false);
    expect(unresolvedLifecycleStop({ ...failed, disconnectStop: { ...goodStop, serviceReportedReady: false } })).toBe(true);
  });

  it('latest explicit disconnect evidence takes precedence without inventing a proof', () => {
    expect(unresolvedLifecycleStop(null)).toBe(false);
    expect(unresolvedLifecycleStop(status)).toBe(false);
    expect(unresolvedLifecycleStop({ ...status, stop: goodStop })).toBe(false);
    expect(unresolvedLifecycleStop({ ...status, stop: goodStop,
      disconnectStop: { ...goodStop, serviceReportedReady: false } })).toBe(true);
  });
});
