import type { NativeTimeStick, V3MeasuredSample, V3ObservedMessage, V3RunStatus } from './native';

export type V3ServiceProtocol = 'v1' | 'v2';
export type LifecycleManagementConnection = {
  protocolName: 'TSV3v2';
  interfaceName: string;
  localControlIPv4: string;
  bootTokenHex: string;
  phase: 0;
  phaseError: number;
  generation: number;
  leaseRemainingMilliseconds: number;
  runRemainingMilliseconds: number;
  cookieHighWater: number;
  timingInformationAvailable: false;
  independentHardwareRestorationVerified: false;
};
export type LifecycleStopReport = {
  requested: boolean;
  serviceReportedReady: boolean;
  phase?: number;
  phaseError?: number;
  generation?: number;
  error?: string;
  independentHardwareRestorationVerified: false;
};
export type LifecycleRunStatus = {
  protocol: 'TSV3v2';
  state: 'idle' | 'ready' | 'running' | 'completed' | 'failed' | 'cancelled';
  stage: string;
  connected: boolean;
  serviceRestartRequired: boolean;
  management?: LifecycleManagementConnection;
  runId?: string;
  samples: V3MeasuredSample[];
  observedMessages?: V3ObservedMessage[];
  observedMessagesDropped?: number;
  observedMessageClockDomain?: 'host_monotonic_nanoseconds';
  observedMessageTimeMeaning?: 'event_retrieval_completion';
  restoration: 'not_required' | 'verified' | 'unverified';
  restorationExplanation: string;
  controlCompleted: boolean;
  stop?: LifecycleStopReport;
  disconnectStop?: LifecycleStopReport;
  error?: string;
  hasExport: boolean;
  ptpSynchronized: false;
  independentHardwareRestorationVerified: false;
  timingEvidenceSource: 'last_explicit_run';
};

export function lifecycleAvailable(module: NativeTimeStick | null): boolean {
  return !!module && ['v3LifecycleIdentify', 'v3LifecycleStartFollower', 'v3LifecycleRunStatus',
    'v3LifecycleStopFollower', 'v3LifecycleSuspend', 'v3LifecycleExportRun', 'v3LifecycleDisconnect']
    .every((name) => typeof module[name as keyof NativeTimeStick] === 'function');
}

/** Maps actual run evidence into the existing graph/report view, never into v1 capabilities or a clock. */
export function lifecycleRunView(value: LifecycleRunStatus): V3RunStatus {
  return {
    connected: value.connected, running: value.state === 'running', kind: 'follower', runId: value.runId,
    state: value.state === 'ready' ? 'idle' : value.state, stage: value.stage, samples: value.samples,
    observedMessages: value.observedMessages, observedMessagesDropped: value.observedMessagesDropped,
    observedMessageClockDomain: value.observedMessageClockDomain, observedMessageTimeMeaning: value.observedMessageTimeMeaning,
    error: value.error, frequencyRestoration: value.restoration, restorationExplanation: value.restorationExplanation,
    measuredControlRunCompleted: value.controlCompleted, ptpSynchronized: false, reportAvailable: value.hasExport,
  };
}

export function unresolvedLifecycleStop(value: LifecycleRunStatus | null): boolean {
  const stop = value?.disconnectStop ?? value?.stop;
  return !!stop && !stop.serviceReportedReady;
}

export function lifecycleCanStart(identity: LifecycleManagementConnection | null,
  interfaceName: string, localIPv4: string): boolean {
  return identity?.protocolName === 'TSV3v2' && identity.phase === 0 &&
    identity.interfaceName === interfaceName && identity.localControlIPv4 === localIPv4;
}
