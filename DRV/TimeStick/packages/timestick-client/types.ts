import type { AppServoStatus, AppServoRun } from "./app-servo";
export type GNSSChunk = Readonly<{
  sequence: number; deviceSequence: number; bytesBase64: string; receivedMonotonicMilliseconds: number; discontinuity: boolean;
}>;
export type PPSInputSample = Readonly<{ pulse: number; seconds: string; nanoseconds: number }>;
export type PPSInputHistory = Readonly<{
  id: string; mac: string; connector: 'gnss-header' | 'ufl'; polarity: number; samples: readonly PPSInputSample[];
}>;
export type GNSSSnapshot = Readonly<{
  availability: 'unknown' | 'unsupported' | 'available'; active: boolean;
  supportedBaudRates: number[]; baudRate?: number; framing?: '8N1';
  statusAgeSeconds?: number; lastRXAgeSeconds?: number; rxBytes: number; droppedBytes: number;
  clientDroppedBytes: number; overflow: boolean; counterSaturated?: boolean;
  sessionID: string; generation?: number; mac?: string; chunks: GNSSChunk[];
  error?: string; mayOwnRX: boolean; mayOwnIO?: boolean;
  ioProtocolVersion?: number; sharedControls?: boolean; serialMode?: 'off' | 'rx' | 'tx' | 'fault';
  leaseSeconds?: number; txAcceptedTotal?: number; lastTXAccepted?: number;
  pps?: Readonly<{ mode: 'off' | 'input' | 'output'; connector: 'gnss-header' | 'ufl'; polarity: number;
    captureFresh: boolean; captureAgeSeconds: number; observedCaptures: number; seconds: string; nanoseconds: number; fault: boolean }>;
  ppsHistory?: PPSInputHistory;
  ptm?: Readonly<{ ageSeconds: number; superSpeed: boolean; usbActive: boolean; enabled: boolean; linkDelayValid: boolean;
    captureEnabled: boolean; autoUpdate: boolean; counterStable: boolean; measurementOnly: boolean; generation: number;
    successfulMeasurements: number; failedMeasurements: number; rawLinkDelay: number; rawPHCWords: number[]; crossTimestampQualified: false }>;

}>;
export type GNSSCommand = Readonly<{ operation: 'identify' | 'start' | 'stop' | 'startTX' | 'write' | 'pps' | 'ptm';
  baudRate?: number; headerOutputAcknowledged?: boolean; hex?: string;
  mode?: 'off' | 'input' | 'output'; connector?: 'gnss-header' | 'ufl'; polarity?: 0 | 1 }>;


export type MIDITimingRecord = {
  sequence: number; mac: string; kind: 'heartbeat' | 'clock' | 'exchange'; domain: number;
  flags: number; generation: number; syncSequence?: number; delaySequence?: number;
  t1?: MIDIClockStamp; t2?: MIDIClockStamp; t3?: MIDIClockStamp; t4?: MIDIClockStamp;
  offsetNumerator?: string; delayNumerator?: string; addend?: number;
  relativeSeconds?: number; runElapsedSeconds?: number; receivedMonotonicNanoseconds?: string; receivedAt?: string;
  clock?: { seconds: string; nanoseconds: number }; hardwareTimestampClaims: boolean;
  offsetNanoseconds?: number; meanPathDelayNanoseconds?: number; acknowledgedCorrectionPPB?: number;
};
export type MIDIClockStamp = { seconds: string; nanoseconds: number };
export type MIDIGMRecord = {
  kind: 'grandmaster'; profile: 'HardwareGM'; sequence: number; mac: string; flags: number; domain: number; generation: number;
  clock?: MIDIClockStamp; syncSequence?: number; delaySequence?: number; t1?: MIDIClockStamp; t4?: MIDIClockStamp;
  syncTimestampCount: number; followUpDMACompletions: number; delayRequestTimestampCount: number; delayResponseDMACompletions: number;
  ignoredRequests: number; timestampErrors: number; phase: number; error: number; remainingSeconds: number;
  nominalAndBuffersRestored: boolean; armed: boolean; hardwareTimestampClaims: boolean; rawPayloadHex: string;
  receivedAt?: string; relativeSeconds?: number; receivedMonotonicNanoseconds?: string;
};
export type MIDIGMStatus = { latest?: MIDIGMRecord; snapshots: MIDIGMRecord[]; uniqueSnapshots: number; repeatedSnapshots: number; droppedSnapshots: number; ageSeconds?: number };
export type MIDIRole = 'follower' | 'grandmaster';
export type MIDIRoleSelection = MIDIRole | 'automatic';
export type MIDIControlStatus = { domainSupported?: boolean; appServoSupported?: boolean; acknowledgedCorrectionPPB?: number; addend?: number; applicationDelayNs?: number; exchangeRateHz?: number; exchangeRateSupported?: boolean; sequence: number; operation: number; result: number; phase: number; error: number; generation: number; remainingSeconds: number; nominalAndBuffersRestored: boolean; armed: boolean; profile: string; domain: number; maximumDurationSeconds: number; continuousSupported?: boolean; leaseSeconds?: number; hardwareGrandmasterSupported?: boolean; dualRoleSupported?: boolean; supportedRoles?: MIDIRole[] };
export type MIDIControlEvent = MIDIControlStatus & { receivedAt?: string; receivedMonotonicSeconds?: number };
export type MIDITimingStatus = { domainSupported?: boolean; appServo?: AppServoStatus; appServoRuns?: AppServoRun[]; exchangeRateHz?: number; exchangeRateSupported?: boolean; controlEvents?: MIDIControlEvent[]; connected: boolean; receiving: boolean; frames: number;
  sourceName?: string; ageSeconds?: number; records: MIDITimingRecord[]; commandsSupported: boolean;
  gnss?: GNSSSnapshot;
  grandmaster?: MIDIGMStatus;
  selectedRole?: MIDIRoleSelection; automaticRoleSupported?: boolean; electedRole?: MIDIRole | 'listening'; recordedRoles?: MIDIRole[];
  continuousNegotiated?: boolean; continuousRun?: boolean; renewalError?: string;
  commandPortAvailable?: boolean; commandBusy?: boolean; control?: MIDIControlStatus; controlAgeSeconds?: number;
  sessionID?: string; uniqueExchanges?: number; repeatedMeasurements?: number; conflictingMeasurements?: number;
  droppedExchanges?: number; lastMeasurementAgeSeconds?: number; exchanges?: MIDITimingRecord[];
  reportAvailable?: boolean; saveError?: string; mayOwnActiveRun?: boolean; shutdownError?: string;
  interruptionReason?: string; screenAwake?: boolean };
export type MIDISavedRun = { id: string; startedAt: string; sampleCount: number; uniqueExchanges: number; deviceMAC?: string; bytes: number; firmwareRole?: 'HardwareGM' | 'DualRole' };
