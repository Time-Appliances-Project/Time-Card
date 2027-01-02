import { collectPPSCapture, ppsCaptureCSV, type PPSCapture } from '../../../packages/timestick-client/pps-capture';
import type { MIDIGMRecord, MIDITimingRecord, PPSInputHistory, PPSInputSample } from '../../../packages/timestick-client/types';
import { measurementCSV } from '../../../packages/timestick-client/measurement-csv';
import { wait, waitFor, type MidiDevices } from './midi-port';
import { applyPPS, connect, controller, snapshot, start, type RunOptions } from './timing';

export { defaultAppServo as defaultServoConfig } from '../../../packages/timestick-client/app-servo';
export { ppsPhaseComparison, ppsPhaseNs } from '../../../packages/timestick-client/pps-phase';
export { ppsCaptureCSV } from '../../../packages/timestick-client/pps-capture';
export { servoConfig } from './timing';
export type {
  AppServoConfig, CustomServo, ServoAcknowledgment, ServoAlgorithm, ServoLimits, ServoMeasurement,
} from '../../../packages/timestick-client/app-servo';
export type { MIDIGMRecord, MIDITimingRecord, MIDITimingStatus, PPSInputSample } from '../../../packages/timestick-client/types';
export type { PPSCapture } from '../../../packages/timestick-client/pps-capture';
export type { MidiDevices, MidiInput, MidiOutput } from './midi-port';
export type { RunOptions } from './timing';

export type PPSEdge = 'rising' | 'falling';
export type PPSConnector = 'ufl' | 'gnss-header';
export type PPSConfiguration = { mode: 'off' } | {
  mode: 'input' | 'output';
  connector?: PPSConnector;
  edge?: PPSEdge;
};

export type TimeStickEvent =
  | { type: 'ptp-exchange'; record: MIDITimingRecord }
  | { type: 'grandmaster'; record: MIDIGMRecord }
  | { type: 'pps-edge'; captureId: string; connector: PPSConnector; edge: PPSEdge; sample: PPSInputSample }
  | { type: 'gap'; stream: 'ptp-exchange' | 'grandmaster' | 'pps-edge'; missed: number };

const pollIntervalMs = 100;

/** One local USB MIDI session. List devices before connecting by ID. */
export class TimeStick {
  readonly #hardware;
  #operating = false;
  #capture: PPSCapture | null = null;
  readonly #pageLifecycle?: EventTarget;
  readonly #closeTransport = () => this.#hardware.midi.close();

  constructor(devices: MidiDevices, { pageLifecycle }: { pageLifecycle?: EventTarget } = {}) {
    this.#hardware = controller(devices, { allowPPSOutput: true });
    this.#pageLifecycle = pageLifecycle;
  }

  async #operate<T>(operation: () => Promise<T>): Promise<T> {
    if (this.#operating) throw new Error('Wait for the current Time Stick operation.');
    this.#operating = true;
    try { return await operation(); }
    finally { this.#operating = false; }
  }

  list() {
    return this.#operate(() => this.#hardware.client.sources());
  }

  connect(id: number) {
    return this.#operate(async () => {
      if (this.#hardware.client.status().connected) throw new Error('Disconnect before selecting another Time Stick.');
      this.#capture = null;
      await connect(this.#hardware.client, id);
      this.#pageLifecycle?.addEventListener('pagehide', this.#closeTransport, { once: true });
      return this.status();
    });
  }

  status() {
    return structuredClone(this.#hardware.client.status());
  }

  firmwareInfo() {
    return this.#operate(() => this.#hardware.client.firmwareInfo());
  }

  start(options: RunOptions) {
    return this.#operate(async () => {
      await start(this.#hardware.client, options);
      return this.status();
    });
  }

  /** Wait for a running hardware clock. A follower may still be acquiring PTP. */
  async waitUntilRunning({ timeoutMs = 25_000, signal }: { timeoutMs?: number; signal?: AbortSignal } = {}) {
    if (!Number.isFinite(timeoutMs) || timeoutMs <= 0) throw new Error('Provide a positive wait timeout.');
    const { client } = this.#hardware;
    const ready = await waitFor(() => {
      signal?.throwIfAborted();
      const status = client.status();
      const live = snapshot(status);
      if (live.error || !status.connected || !status.mayOwnActiveRun) {
        throw new Error(live.error ?? 'Start PTP before waiting for the hardware clock.');
      }
      if (status.receiving && status.control?.armed && status.control.phase === 2) return status;
    }, timeoutMs);
    if (!ready) throw new Error('Timed out waiting for the Time Stick hardware clock.');
    return structuredClone(ready);
  }

  setPPS(configuration: PPSConfiguration) {
    return this.#operate(async () => {
      const { client } = this.#hardware;
      const { mode } = configuration;
      if (mode !== 'off' && mode !== 'input' && mode !== 'output') throw new Error('Choose PPS input, output, or off.');
      const connector = mode === 'off' ? 'ufl' : configuration.connector ?? 'ufl';
      const edge = mode === 'off' ? 'rising' : configuration.edge ?? 'rising';
      if (edge !== 'rising' && edge !== 'falling') throw new Error('Choose a rising or falling PPS edge.');
      if (connector !== 'ufl' && connector !== 'gnss-header') throw new Error('Choose a u.FL or GNSS header PPS connector.');
      this.#collectPPS();
      if (!await waitFor(() => client.status().commandBusy ? undefined : true, 2_000)) {
        throw new Error('Time Stick is busy. Retry PPS configuration after the active command.');
      }
      const status = await applyPPS(client, mode, { connector, polarity: edge === 'rising' ? 1 : 0 });
      this.#collectPPS(status.ppsHistory);
      return structuredClone(status);
    });
  }

  stop() {
    return this.#operate(async () => {
      await this.#hardware.client.command(3);
      this.#collectPPS();
      return this.status();
    });
  }

  disconnect() {
    return this.#operate(async () => {
      const { client } = this.#hardware;
      this.#collectPPS();
      try {
        await client.disconnect();
        const status = client.status();
        if (status.shutdownError) throw new Error(status.shutdownError);
      } finally {
        this.#pageLifecycle?.removeEventListener('pagehide', this.#closeTransport);
        this.#closeTransport();
      }
    });
  }

  report() {
    return structuredClone(this.#hardware.client.runReport());
  }

  measurementsCSV() {
    const report = this.#hardware.client.runReport();
    return measurementCSV(report.samples, report.grandmaster.snapshots);
  }

  #collectPPS(history = this.#hardware.client.status().gnss?.ppsHistory) {
    if (history) this.#capture = collectPPSCapture(this.#capture, history);
    return this.#capture;
  }

  /** Latest PPS capture. Consume events during long captures to retain every sample. */
  ppsCapture() {
    return structuredClone(this.#collectPPS());
  }

  ppsCSV() {
    const capture = this.#collectPPS();
    return capture ? ppsCaptureCSV(capture) : null;
  }

  /** Replay retained data first, then stream until the connection closes or the signal aborts. */
  async *events({ signal }: { signal?: AbortSignal } = {}): AsyncGenerator<TimeStickEvent> {
    const { client } = this.#hardware;
    const initial = client.status();
    if (!initial.connected) throw new Error('Connect a Time Stick before streaming events.');
    let exchangeCount = 0;
    let grandmasterCount = 0;
    let captureId: string | undefined;
    let pulse = 0;
    while (!signal?.aborted) {
      const status = client.status();
      if (!status.connected || status.sessionID !== initial.sessionID) return;
      const ptp = status.exchanges ?? [];
      const ptpTotal = status.uniqueExchanges ?? 0;
      const ptpMissed = ptpTotal - ptp.length - exchangeCount;
      if (ptpMissed > 0) yield { type: 'gap', stream: 'ptp-exchange', missed: ptpMissed };
      for (const record of ptp.slice(Math.max(0, ptp.length - (ptpTotal - exchangeCount)))) {
        if (signal?.aborted) return;
        yield { type: 'ptp-exchange', record: structuredClone(record) };
      }
      exchangeCount = ptpTotal;

      const gm = status.grandmaster?.snapshots ?? [];
      const gmTotal = status.grandmaster?.uniqueSnapshots ?? 0;
      const gmMissed = gmTotal - gm.length - grandmasterCount;
      if (gmMissed > 0) yield { type: 'gap', stream: 'grandmaster', missed: gmMissed };
      for (const record of gm.slice(Math.max(0, gm.length - (gmTotal - grandmasterCount)))) {
        if (signal?.aborted) return;
        yield { type: 'grandmaster', record: structuredClone(record) };
      }
      grandmasterCount = gmTotal;

      const capture = this.#collectPPS(status.gnss?.ppsHistory);
      if (capture) {
        if (captureId !== capture.id) { captureId = capture.id; pulse = 0; }
        const start = capture.samples.findLastIndex(sample => sample.pulse <= pulse) + 1;
        for (const sample of capture.samples.slice(start)) {
          if (signal?.aborted) return;
          if (sample.pulse > pulse + 1) yield { type: 'gap', stream: 'pps-edge', missed: sample.pulse - pulse - 1 };
          pulse = sample.pulse;
          yield { type: 'pps-edge', captureId, connector: capture.connector,
            edge: capture.polarity === 1 ? 'rising' : 'falling', sample: { ...sample } };
        }
      }
      if (signal?.aborted) return;
      await wait(pollIntervalMs);
    }
  }
}
