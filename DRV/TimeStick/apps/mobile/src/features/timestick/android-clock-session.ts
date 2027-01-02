import { uint } from '../../../../../packages/timestick-client/wire';
import { captureReadinessError, correlateWindowsPTM, PTMNotReady } from '../../../../../packages/timestick-client/host-ptm';
import { ClockFit, ClockNotReady, clockSample } from '../../../../../packages/timestick-client/clock-fit';
import type { TimeStickClient } from '../../../../../packages/timestick-client/client';
import type { NativePort } from '../../../../../packages/timestick-client/port';
import type { ClockBridgeDirection, ClockBridgeStatus, ClockPulseOptions } from './clock-bridge';
import { validateClockPulseOptions } from './clock-bridge';
import { devicePTMStatus, type DevicePTMCapture } from '../../../../../packages/timestick-client/ptm-wire';

// Raised only after an acknowledged epoch write and a clean device-initiated stop.
class StartupStop extends Error {
  constructor(readonly run: number) { super('The Time Stick stopped during clock initialization.'); }
}

type Outputs = ClockBridgeStatus['pulses'] & { error?: string; ready?: boolean };
export class AndroidClockSession {
  active = false;
  private stopping = false;
  private direction: ClockBridgeDirection = 'fromStick';
  private state = 'idle'; private error?: string; private token = 0; private work?: Promise<void>;
  private fit = new ClockFit(); private hostOwned = false; private lastSecond?: bigint;
  private pulseError?: string;
  private hostOffsetNs?: number;
  private appliedPPB?: number;
  private ptm?: DevicePTMCapture; private ptmState = 'not-checked'; private ptmError?: string;
  private ptmDisabled = false; private nextPTM = 0; private ptmRun?: number;
  private hostPTMUsed = false; private hostPTMError?: string; private hostGeneration?: number;
  private clockReady?: boolean;
  private link?: { valid: boolean; generation: number; at: number };
  private nextLinkRead = 0;
  private async checkLink(run: number, token: number, force = false) {
    if (!force && this.client.now() < this.nextLinkRead) return;
    this.nextLinkRead = this.client.now() + 600;
    try {
      const link = await this.client.windowsLinkOnClockLane(run);
      this.check(token);
      this.link = { valid: link.linkDelayValid, generation: link.generation, at: this.client.now() };
      return link;
    } catch { this.check(token); this.link = undefined; }
  }
  constructor(private client: TimeStickClient, private port: NativePort, private platform: 'windows' | 'linux' | 'android' = 'android') {}
  private get hostPTMSupported() { return this.platform !== 'android'; }
  requireIdle() { if (this.active || this.stopping || this.hostOwned) throw new Error('Stop the clock bridge before changing Time Stick settings.'); }
  private check(token: number) { if (!this.active || token !== this.token) throw new Error('Clock bridge stopped.'); }
  async start(direction: ClockBridgeDirection) {
    this.requireIdle(); if (!['fromStick', 'toStick'].includes(direction)) throw new Error('Invalid clock direction.');
    if (!this.client.status().connected) throw new Error('Connect and identify Time Stick first.');
    await this.port.call('pulseStop');
    this.requireIdle(); this.direction = direction; this.active = true; this.state = 'acquiring'; this.error = undefined;
    this.hostOffsetNs = this.appliedPPB = undefined;
    this.fit.reset(); this.lastSecond = undefined; this.pulseError = undefined; const token = ++this.token;
    this.client.resetClockPTM(); this.ptm = undefined; this.ptmRun = undefined;
    this.hostPTMUsed = false; this.hostPTMError = undefined; this.hostGeneration = undefined;
    this.clockReady = undefined; this.link = undefined; this.nextLinkRead = 0;
    this.ptmState = 'checking'; this.ptmError = undefined; this.ptmDisabled = false; this.nextPTM = 0;
    this.work = this.run(token); return this.status();
  }
  private async run(token: number) {
    const session = this.client.status().sessionID;
    try {
      try { await this.stream(token); }
      catch (e) {
        if (!(e instanceof StartupStop)) throw e;
        // The command lane must be released before Stop. Never start again
        // after user cancellation, a changed connection or a failed cleanup.
        this.check(token);
        const sameConnection = () => {
          const s = this.client.status();
          if (!session || session !== s.sessionID || !s.connected || s.gnss?.mayOwnRX ||
              s.control?.generation !== e.run) throw new Error('Clock ownership changed during startup.');
        };
        sameConnection();
        await this.client.stopHostPTM(); this.check(token); sameConnection();
        const stopped = await this.client.command(3);
        this.hostOwned = false;
        this.check(token);
        if (stopped.generation !== e.run || stopped.phase !== 9 || stopped.armed ||
            stopped.error || !stopped.nominalAndBuffersRestored) throw e;
        await new Promise(r => setTimeout(r, 500));
        this.check(token); sameConnection();
        this.client.resetClockPTM(); this.fit.reset(); this.link = undefined; this.nextLinkRead = 0;
        await this.stream(token, e.run);
      }
    } catch (e) {
      if (token === this.token && this.active) { this.active = false; this.state = 'failed'; this.error = e instanceof Error ? e.message : String(e); }
    } finally {
      this.stopping = true;
      if (this.hostPTMSupported) await this.client.stopHostPTM().catch(() => undefined);
      await this.port.call('pulseStop').catch(() => undefined);
      if (this.hostOwned) {
        try { await this.client.command(3); this.hostOwned = false; this.clockReady = false; }
        catch (e) { this.error = `${this.error ?? ''} Stop was not confirmed: ${String(e)}`; }
      }
      this.stopping = false;
    }
  }
  private cleanStop(raw: number[], run: number) {
    const b = Uint8Array.from(raw);
    return b.length === 64 && b[8] === 8 && b[9] === 3 && b[10] === 9 && !uint(b, 12) &&
      uint(b, 16) === run && b[30] === 1 && !b[31] && !uint(b, 60);
  }
  private async stream(token: number, retryRun?: number) {
    let initializedRun: number | undefined;
    let first = true, integral = 0, previous = 0n, wall: { host: bigint; utc: bigint } | undefined;
    if (this.direction === 'toStick') {
      const idle = await this.client.command(1); this.check(token);
      if (retryRun !== undefined && (idle.generation !== retryRun || idle.phase !== 9 ||
          idle.armed || idle.error || !idle.nominalAndBuffersRestored)) throw new Error('Clock changed before reacquisition.');
      const current = this.client.status();
      if (current.mayOwnActiveRun || current.gnss?.mayOwnRX || current.control?.armed) throw new Error('Stop PTP and PPS/serial first.');
      if (this.hostPTMSupported) {
        // Controller discovery can be slow after Windows boots. Do it while
        // the stick is idle, before Start and the firmware's adjustment lease.
        // A missing warm-up frame is not a lock failure; acquisition verifies
        // its own pair and decides whether to use the MIDI fallback.
        await this.client.prepareHostPTM().catch(() => undefined);
        this.check(token);
      }
      await this.client.clockTransaction(async request => {
        const snapshot = await request(8); this.check(token);
        if (retryRun !== undefined && !this.cleanStop(snapshot.raw, retryRun)) throw new Error('Clock changed before reacquisition.');
        this.hostOwned = true;
        await request(2); this.check(token);
      });
    }
    const readyDeadline = Date.now() + 4000;
    let calibrationDeadline: number | undefined;
    while (this.active && token === this.token) {
      let generationChanged = false;
      await this.client.clockTransaction(async request => {
        const reply = await request(8); this.check(token);
        let sample;
        try { sample = clockSample(reply); this.clockReady = true; }
        catch (e) {
          this.clockReady = e instanceof ClockNotReady ? false : undefined;
          if (this.hostPTMSupported) {
            const run = uint(Uint8Array.from(reply.raw), 16);
            const retryable = this.platform === 'windows' && retryRun === undefined &&
              this.direction === 'toStick' && this.hostOwned && initializedRun === run && run !== 0 &&
              e instanceof ClockNotReady && !this.fit.samples.length && !this.hostPTMUsed &&
              !this.hostPTMError && this.cleanStop(reply.raw, run);
            const link = await this.checkLink(run, token, retryable);
            if (retryable && link?.linkDelayValid && link.usbActive && link.enabled && link.autoUpdate)
              throw new StartupStop(run);
          }
          if (first && this.direction === 'toStick' && Date.now() < readyDeadline) return;
          throw e;
        }
        if (this.direction === 'toStick') {
          if (!sample.hostControlled) throw new Error('Time Stick left host clock mode.');
          const current = { host: BigInt(reply.wallHost), utc: BigInt(reply.wallNs) };
          if (wall && Math.abs(Number(current.utc - wall.utc - (current.host - wall.host))) > 5e6) throw new Error('System time changed. Synchronize again.');
          wall = current;
          const target = wall.utc + sample.midpoint - wall.host;
          if (first) {
            const seconds = target / 1000000000n - sample.device / 1000000000n;
            const nanos = target % 1000000000n - sample.device % 1000000000n;
            if (seconds < -2147483648n || seconds > 2147483647n) throw new Error('Initial clock epoch difference is too large.');
            await request(10, Number(nanos), Number(BigInt.asUintN(32, seconds)), sample.run);
            this.check(token); initializedRun = sample.run; first = false; this.fit.reset(); return;
          }
        }
        if (this.hostPTMSupported && !this.hostPTMError) {
          calibrationDeadline ??= Date.now() + 1500;
          try {
            const { capture, frame, start } = await this.client.windowsPTMOnClockLane(sample.run);
            this.check(token);
            const closingReply = await request(8); this.check(token);
            let closing;
            try { closing = clockSample(closingReply); }
            catch (error) {
              this.clockReady = error instanceof ClockNotReady ? false : undefined; await this.checkLink(sample.run, token); throw error;
            }
            if (capture.status === 1) {
              await this.checkLink(sample.run, token);
              const same = this.link && this.link.generation === capture.generation;
              throw captureReadinessError(same ? this.link?.valid : undefined);
            }
            if (closing.run !== sample.run || closing.generation !== sample.generation ||
                (this.ptm && (capture.generation !== this.ptm.generation || capture.sequence <= this.ptm.sequence)) ||
                (this.hostGeneration !== undefined && frame.generation !== this.hostGeneration)) {
              throw new Error('USB clock generation changed or capture was replayed.');
            }
            sample = correlateWindowsPTM(frame, capture, start, sample);
            this.link = { valid: true, generation: capture.generation, at: this.client.now() };
            if (!this.hostPTMUsed) this.fit.reset();
            this.ptm = capture; this.ptmState = 'available'; this.hostGeneration = frame.generation;
            this.hostPTMUsed = true;
          } catch (error) {
            this.check(token);
            if (this.hostPTMUsed || error instanceof ClockNotReady) throw error;
            const reason = error instanceof Error ? error.message : String(error);
            if (Date.now() >= calibrationDeadline || !(error instanceof PTMNotReady)) {
              this.hostPTMError = reason;
              await this.client.stopHostPTM();
            }
          }
        }
        first = false; const revision = this.fit.revision; this.fit.add(sample);
        generationChanged = revision !== this.fit.revision;
        if (this.direction === 'toStick' && wall) {
          this.hostOffsetNs = Number(wall.utc + sample.midpoint - wall.host - sample.device);
          this.appliedPPB = (sample.addend - 2147483648) / 2147483648 * 1e9;
          let desired = 0;
          if (this.fit.locked(sample.received)) {
            const phase = Number(wall.utc + sample.midpoint - wall.host - this.fit.time(sample.midpoint));
            if (Math.abs(phase) > 50e6) throw new Error('Clock offset exceeded the correction range.');
            const dt = previous ? Math.min(.5, Math.max(0, Number(sample.midpoint - previous) / 1e9)) : 0;
            integral = Math.max(-100000, Math.min(100000, integral + phase * .02 * dt));
            desired = Math.max(-100000, Math.min(100000, integral + phase * .25));
          }
          // Firmware requires a recent host-clock sample immediately before a trim.
          // A controller or firmware PTM read can consume that window.
          let applied = this.appliedPPB;
          if (this.hostPTMSupported) {
            const fresh = clockSample(await request(8)); this.check(token);
            if (!fresh.hostControlled || fresh.run !== sample.run || fresh.generation !== sample.generation) throw new Error('Clock ownership changed before correction.');
            applied = (fresh.addend - 2147483648) / 2147483648 * 1e9;
          }
          await request(9, Math.round(Math.max(applied - 9900, Math.min(applied + 9900, desired))), 0, sample.run);
          this.check(token); previous = sample.midpoint;
        }
      });
      this.check(token);
      const run = this.fit.samples.at(-1)?.run;
      if ((!this.hostPTMSupported || !!this.hostPTMError) && run !== undefined && !this.ptmDisabled && this.client.now() >= this.nextPTM) {
        try {
          if (this.ptmRun !== run) { this.ptm = undefined; this.ptmRun = run; }
          const capture = await this.client.clockPTMSample(run); this.check(token);
          if (this.ptm && capture.generation === this.ptm.generation && capture.sequence <= this.ptm.sequence) throw new Error('PTM capture sequence did not advance.');
          this.ptm = capture; this.ptmState = 'available'; this.ptmError = undefined;
        } catch (e) {
          this.check(token); this.ptm = undefined; this.ptmDisabled = true; this.ptmState = 'unavailable';
          this.ptmError = e instanceof Error ? e.message : String(e);
        }
        this.nextPTM = this.client.now() + 1000;
      }
      if (this.hostPTMSupported && this.hostPTMError && run !== undefined) {
        await this.client.clockTransaction(() => this.checkLink(run, token));
      }
      const info = await this.port.call<{ now: string }>('clockNow'); this.check(token);
      const now = BigInt(info.now), locked = this.fit.locked(now);
      this.state = locked ? 'locked' : 'acquiring';
      await this.updatePulses(token, now, generationChanged);
      await new Promise(r => setTimeout(r, 200));
    }
  }
  private async updatePulses(token: number, now: bigint, generationChanged: boolean) {
    try {
      const outputs = await this.port.call<Outputs>('pulseStatus'); this.check(token);
      if (outputs.error) this.pulseError = outputs.error;
      if (!outputs.active) return;
      if (generationChanged) throw new Error('The Time Stick clock generation changed. Restart pulses after lock.');
      if (!this.fit.locked(now)) throw new Error('Clock confidence was lost. Restart pulses after lock.');
      await this.port.call('pulseConfidence', { until: String(this.fit.samples.at(-1)!.received + 1000000000n) });
      this.check(token);
      if (!outputs.ready) return;
      let second = this.fit.time(now) / 1000000000n + 1n, host = this.fit.hostTime(second * 1000000000n);
      if (host - now < 400000000n) { second++; host = this.fit.hostTime(second * 1000000000n); }
      if (second !== this.lastSecond && host - now <= 1100000000n) {
        await this.port.call('pulseSchedule', { host: String(host) }); this.check(token); this.lastSecond = second;
      }
    } catch (error) {
      this.check(token);
      this.pulseError = error instanceof Error ? error.message : String(error);
      this.lastSecond = undefined;
      // A clock/USB failure still goes through run() and releases hardware.
      // Keep the bridge only when cancellation of the output queue succeeds.
      await this.port.call('pulseStop');
    }
  }
  async stop() {
    this.active = false; this.stopping = true; this.token++;
    await this.port.call('pulseStop').catch(() => undefined);
    await this.work; this.work = undefined; this.stopping = false;
    if (this.hostOwned) { await this.client.command(3); this.hostOwned = false; this.clockReady = false; }
    this.state = 'idle'; this.error = undefined; this.ptm = undefined; this.ptmState = 'stopped'; this.ptmError = undefined;
    this.client.resetClockPTM(); return this.status();
  }
  async startPulses(options: ClockPulseOptions) {
    const invalid = validateClockPulseOptions(options); if (invalid) throw new Error(invalid);
    const token = this.token, info = await this.port.call<{ now: string }>('clockNow');
    this.check(token); if (!this.fit.locked(BigInt(info.now))) throw new Error('Wait for the clock bridge to lock.');
    await this.port.call('pulseStart', { ...options, until: String(this.fit.samples.at(-1)!.received + 1000000000n) });
    try { this.check(token); } catch (e) { await this.port.call('pulseStop'); throw e; }
    this.lastSecond = undefined; this.pulseError = undefined; return this.status();
  }
  async stopPulses() { await this.port.call('pulseStop'); this.lastSecond = undefined; this.pulseError = undefined; return this.status(); }
  async status(): Promise<ClockBridgeStatus> {
    const info = await this.port.call<{ now: string }>('clockNow'), now = BigInt(info.now);
    const pulses = await this.port.call<Outputs>('pulseStatus');
    const locked = this.active && this.fit.locked(now), time = locked ? this.fit.time(now) : undefined;
    const last = this.fit.samples.at(-1);
    return { active: this.active, state: this.state, direction: this.direction, locked, samples: this.fit.samples.length,
      driftPPM: (this.fit.rate - 1) * 1e6, ...(Number.isFinite(this.fit.estimated(now)) ? { estimatedUncertaintyNs: this.fit.estimated(now), fitResidualNs: this.fit.residual } : {}),
      ...(this.direction === 'toStick' && this.active ? { hostOffsetNs: this.hostOffsetNs, appliedPPB: this.appliedPPB } : {}),
      roundTripNs: last?.roundTrip, error: this.error, pulseError: pulses.error ?? this.pulseError, ...(time === undefined ? {} : { clock: { seconds: String(time / 1000000000n), nanoseconds: Number(time % 1000000000n) } }),
      sourceScale: this.direction === 'toStick' ? 'System UTC' : 'Time Stick source time', systemClockChanged: false, physicalOnsetMeasured: false, midiTimestampUsed: false,
      clockTransport: this.active && this.hostPTMUsed ? 'usbPTM' : 'usbMIDI', hostPTMError: this.hostPTMError, absoluteAccuracyQualified: false, systemClockDisciplineAvailable: false,
      ptm: { ...(this.active && this.ptm ? { ...devicePTMStatus(this.ptm, this.client.now()), hostCorrelated: this.hostPTMUsed, usedForClockFit: this.hostPTMUsed } : { state: this.ptmState, valid: false, hostCorrelated: false, atomicCapture: false, usedForClockFit: false }), ...(this.hostPTMSupported ? {
        clockReady: this.clockReady,
        calibrated: this.link && this.client.now() - this.link.at <= 2500 ? this.link.valid : undefined,
      } : {}) },
      ptmError: this.ptmError, pulses };
  }
}
