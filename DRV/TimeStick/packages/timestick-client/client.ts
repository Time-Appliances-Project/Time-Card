import type { GNSSCommand, GNSSSnapshot, MIDIControlStatus, MIDISavedRun, MIDITimingRecord, MIDITimingStatus, MIDIRole, MIDIRoleSelection, MIDIGMRecord } from './types';
import { MIDIFramer, hex, put, telemetry, timingCommand, timingReply, uint } from './wire';
import { AppServoEngine } from './servo-engine';
import { customServoConfig, defaultAppServo, validateAppServo, type CustomServo, type AppServoConfig, type AppServoStatus, type AppServoRun } from './app-servo';
import { grandmasterTelemetry } from './gm-wire';
import { base64, NativePort, unbase64 } from './port';
import { baudRates, gnssChunk, gnssCommand, gnssReply } from './gnss-wire';
import { deviceInfo, unavailableDeviceMAC, ramImage, updatePacket, updateReply } from './update-wire';
import { ramFirmwareTrust, type RAMFirmwareTrust } from '../timestick-firmware/ram-package';
import { decodeRAMAuth, ramAuthDevice, ramAuthPacket, RAMAuthorizationSession, RAMAuthTimeout } from './ram-auth';
import { prepareRAMInput, requireRAMLoadTarget, type RAMLoadTarget } from './ram-input';
import type { HostUSBFrame } from './host-ptm';
import type { ClockExchange } from './clock-fit';
import { checkedSysex } from './wire';
import { ioCommand, ioOperations, ioPTM, ioSnapshot, ioStatus, ppsValue } from './shared-io';
import { devicePTMCapture, ptmCommand, ptmReply } from './ptm-wire';

type Pending = { accept: (b: Uint8Array) => unknown | null; resolve: (v: never) => void; reject: (e: Error) => void; timer: ReturnType<typeof setTimeout> };
class TimingTimeout extends Error {}
class StaleCorrection extends Error {}
const fail = (s: string) => new Error(s);
const addressBytes = (s: string) => Uint8Array.from(s.split(':').map(x => parseInt(x, 16)));

/** Portable protocol owner. Native adapters independently stop on suspend or a lost JS heartbeat. */
export class TimeStickClient {
  private epoch: string | null = null;
  private framer = new MIDIFramer(); private pending?: Pending; private timer?: ReturnType<typeof setInterval>;
  private polling = false; private busy = false; private sequence = 0; private nonce = 0; private address?: string;
  private startedAt = ''; private origin?: number; private controlAt?: number; private frameAt?: number; private sampleAt?: number;
  private control?: MIDIControlStatus; private frames = 0; private sourceName = ''; private sessionID = '';
  private records: MIDITimingRecord[] = []; private samples: MIDITimingRecord[] = [];
  private fingerprints = new Map<string, string>(); private keys: string[] = [];
  private repeated = 0; private conflicts = 0; private dropped = 0; private unique = 0;
  private mayOwn = false; private continuous = false; private nextRenew = 0; private shutdownError?: string; private renewalError?: string; private saveError?: string;
  private ioVersion: 5 | 6 = 5; private ioPTMAt?: number;
  private ppsInputSequence = 0;
  private gnss: GNSSSnapshot = this.emptyGNSS(); private gnssAt?: number; private gnssRXAt?: number; private gnssSeq = 0; private gnssOffset = 0; private gnssNextRenew = 0;
  private automaticRoleSupported = false;
  private electedRole?: MIDIRole | 'listening';
  private selectedRole: MIDIRoleSelection = 'follower'; private commandProfile = 1;
  private domainSupported?: boolean;
  private domainUnconfirmed = false;
  private rateHz?: number; private rateSupported?: boolean; private servoSupported?: boolean;
  private servoConfig = { ...defaultAppServo }; private servo?: AppServoEngine; private customServo?: CustomServo;
  private onboardServo = false;
  private servoStatus: Omit<AppServoStatus, 'availability' | 'config'> = { state: 'idle' };
  private servoRuns: AppServoRun[] = []; private servoEvents: Record<string, unknown>[] = [];
  private servoOrigin?: bigint; private servoToken?: number; private servoSample?: MIDITimingRecord;
  private sampleRun?: { generation: number; startedAt: number };
  private servoStartedAt = 0; private stopRequested = false; private screenAwake = false;
  private gm: MIDIGMRecord[] = []; private gmAt?: number; private gmSequence?: number; private gmCount = 0; private gmDropped = 0;
  private controlEvents: (MIDIControlStatus & { receivedAt: string })[] = [];
  private droppedControlEvents = 0;
  private ramBusy = false; private ramCancelled = false;
  private ramProgress = { phase: 'idle', completedBytes: 0, totalBytes: 0 };
  private ptmIdentifiedRun?: number;
  resetClockPTM() { this.ptmIdentifiedRun = undefined; }
  async clockPTMSample(run: number) {
    return this.clockTransaction(() => this.devicePTMOnClockLane(run));
  }
  async prepareHostPTM() {
    const epoch = this.epoch;
    if (!epoch) throw fail('Connect Time Stick first.');
    // Windows opens the controller tracker lazily. Discard this first frame:
    // only the fresh pair surrounding a device capture can enter the clock fit.
    await this.port.call<HostUSBFrame>('hostPtmFrame', { epoch });
    if (epoch !== this.epoch) throw fail('Time Stick disconnected during USB clock setup.');
  }
  async stopHostPTM() { if (this.epoch) await this.port.call('hostPtmStop', { epoch: this.epoch }); }
  async windowsPTMOnClockLane(run: number) {
    if (!this.busy || !this.epoch) throw fail('The USB clock session has stopped.');
    const epoch = this.epoch;
    const before = await this.port.call<HostUSBFrame>('hostPtmFrame', { epoch });
    const capture = await this.devicePTMOnClockLane(run);
    const frame = await this.port.call<HostUSBFrame>('hostPtmFrame', { epoch });
    if (epoch !== this.epoch) throw fail('Time Stick disconnected during PTM capture.');
    if (before.generation !== frame.generation) throw fail('Windows USB clock reset during capture.');
    return { capture, frame, start: BigInt(before.observed) };
  }
  private async readClockPTM(run: number, op: 1 | 9) {
    const epoch = this.epoch, address = this.address;
    if (!this.busy || !epoch || !address || this.control?.generation !== run || this.gnss.mayOwnRX) throw fail('Timing ownership changed before PTM capture.');
    const sequence = this.next();
    const raw = await this.exchange(ptmCommand(this.nonce, sequence, op, addressBytes(address)),
      wire => ptmReply(wire, this.nonce, sequence, op, address), op === 9 ? 300 : 1000,
      () => new TimingTimeout(op === 9 ? 'Time Stick did not return the read-only PTM capture within 300 ms. MIDI clock synchronization remains available.' : 'This firmware did not advertise PTM I/O controls.'));
    if (epoch !== this.epoch || this.control?.generation !== run || this.gnss.mayOwnRX) throw fail('Timing session changed during PTM capture.');
    if (raw[9] !== 0) throw fail(`PTM request rejected (${raw[9]}).`);
    return raw;
  }
  private async identifyClockPTM(run: number) {
    if (this.ptmIdentifiedRun === run) return;
    const identity = await this.readClockPTM(run, 1);
    if (identity.length !== 80 || identity[11] !== 1 || identity[78] !== 31) throw fail('Firmware 73.1 PTM capture is unavailable.');
    this.ptmIdentifiedRun = run;
  }
  async windowsLinkOnClockLane(run: number) {
    const epoch = this.epoch, address = this.address;
    if (!this.busy || !epoch || !address || this.control?.generation !== run || this.gnss.mayOwnRX) throw fail('USB timing session changed.');
    await this.identifyClockPTM(run);
    const seq = this.next();
    const link = await this.exchange(ioCommand(this.nonce, seq, ioOperations.ptm, addressBytes(address)),
      wire => ioPTM(wire, this.nonce, seq, address) ?? null, 300);
    if (this.epoch !== epoch || this.control?.generation !== run) throw fail('USB timing session changed.');
    return link;
  }
  private async devicePTMOnClockLane(run: number) {
    await this.identifyClockPTM(run);
    return devicePTMCapture(await this.readClockPTM(run, 9), this.now());
  }
  /** Keep snapshot and correction adjacent on the existing command lane. */
  async clockTransaction<T>(action: (request: (op: number, correction?: number, generation?: number, run?: number) => Promise<ClockExchange>) => Promise<T>): Promise<T> {
    const epoch = this.epoch, deadline = this.now() + 2000;
    while (this.busy && this.epoch === epoch && this.now() < deadline) await new Promise(r => setTimeout(r, 10));
    if (!epoch || epoch !== this.epoch || !this.address || this.busy || this.ramBusy || this.stopRequested) throw fail('Clock command lane is unavailable.');
    this.busy = true;
    try { return await action((op, correction = 0, generation = 0, run = 0) => this.clockRequest(op, correction, generation, run)); }
    finally { this.busy = false; }
  }
  private async clockRequest(op: number, correction: number, generation: number, run: number): Promise<ClockExchange> {
    if (![2, 8, 9, 10].includes(op) || !this.epoch || !this.address) throw fail('Invalid clock operation.');
    if (op === 2) {
      this.resetClockPTM();
      if (this.mayOwn || this.gnss.mayOwnRX || this.shutdownError || !this.control || this.control.armed || !this.control.nominalAndBuffersRestored || this.control.error) throw fail('Stop PTP and PPS/serial before starting the device clock.');
      this.commandProfile = 4; this.mayOwn = true; this.continuous = false; this.servo = undefined;
    }
    if ([9, 10].includes(op) && (!this.mayOwn || this.commandProfile !== 4 || this.control?.generation !== run)) throw fail('Host clock ownership changed.');
    // Firmware accepts a correction only immediately after its snapshot. The
    // transaction holds the command lane while we replace the native Stop guard.
    const sequence = this.next(op === 9 || op === 10 ? 1 : 2), address = this.address;
    const wire = timingCommand(this.nonce, sequence, op, addressBytes(address), false, generation, { profile: this.commandProfile, correction, sampleToken: run });
    await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    const reply = await this.port.call<ClockExchange>('clockExchange', { epoch: this.epoch, bytes: Array.from(wire) });
    const b = Uint8Array.from(reply.raw);
    if (uint(b, 0) !== this.nonce || uint(b, 4) !== sequence || b[8] !== op || hex(b.slice(22, 28)) !== hex(addressBytes(address))) throw fail('Clock reply identity did not match.');
    if (op === 8) {
      if (b.length !== 64 || b[29] !== 127) throw fail('Install clock-bridge firmware to use this feature.');
    } else {
      const r = timingReply(checkedSysex(3, 0x21, b));
      if (!r || r.control.result || r.control.error || r.control.profile !== 'HostClock' || !r.control.armed || !r.control.generation || (run && r.control.generation !== run)) throw fail('Time Stick rejected the clock adjustment.');
      this.control = r.control; this.controlAt = this.now(); this.stopRequested = false;
    }
    return reply;
  }
  constructor(readonly port: NativePort, readonly now = () => performance.now(),
    private readonly ramPolicy: { trust?: RAMFirmwareTrust; appVersion?: string; persistServo?: boolean; sharedIO?: boolean; automaticRole?: boolean } = {}) {}
  private emptyGNSS(): GNSSSnapshot { return { availability: 'unknown', active: false, supportedBaudRates: [], rxBytes: 0, droppedBytes: 0, clientDroppedBytes: 0, overflow: false, sessionID: '', chunks: [], mayOwnRX: false }; }
  startEthernetPeer(id: string, role: MIDIRole) {
    if (!this.epoch || role !== this.selectedRole) throw fail('Connect Time Stick and select its PTP role first.');
    if (this.control?.domain !== 42) throw fail('The built-in Ethernet test peer uses domain 42. Use your external grandmaster for another domain.');
    return this.port.call<{ active: boolean; message: string }>('ethernetPeerStart', { epoch: this.epoch, id, role });
  }
  sources() { return this.port.call<{ id: number; name: string; serial?: string }[]>('sources'); }
  private next(step = 2) { if (this.sequence >= 0xfffffffc) throw fail('Reconnect to renew command identities.'); this.sequence += step; return this.sequence; }
  private async id() { return this.port.call<string>('uuid'); }
  async connect(id: number) {
    if (this.busy || this.ramBusy) throw fail('A device operation is still in progress.');
    await this.connectIdle(id);
  }
  private async connectIdle(id: number) {
    await this.disconnectIdle();
    this.resetClockPTM();
    this.ioPTMAt = undefined; if (!this.gnss.mayOwnRX) this.ioVersion = this.ramPolicy.sharedIO ? 6 : 5;
    const unresolved = this.mayOwn || this.gnss.mayOwnRX;
    const previous = { address: this.address, nonce: this.nonce, sequence: this.sequence, shutdown: this.shutdownError, gnss: this.gnss, profile: this.commandProfile };
    const opened = await this.port.call<{ epoch: string; name: string }>('open', { id });
    this.epoch = opened.epoch; this.sourceName = opened.name; this.framer.clear(); this.address = unresolved ? previous.address : undefined;
    this.sessionID = await this.id(); this.startedAt = new Date().toISOString(); this.nonce = unresolved ? previous.nonce : parseInt(this.sessionID.replaceAll('-', '').slice(0, 8), 16) || 1;
    this.sequence = unresolved ? previous.sequence : 0; this.frames = 0; this.records = []; this.samples = []; this.keys = []; this.fingerprints.clear();
    this.repeated = this.conflicts = this.dropped = this.unique = 0;
    this.automaticRoleSupported = false; this.electedRole = undefined; this.selectedRole = 'follower'; this.commandProfile = unresolved ? previous.profile : 1; this.domainSupported = undefined; this.domainUnconfirmed = false; this.rateHz = undefined; this.rateSupported = this.servoSupported = undefined; this.onboardServo = false;
    this.servo = undefined; this.customServo = undefined; this.servoStatus = { state: 'idle' }; this.servoRuns = []; this.servoEvents = []; this.servoSample = undefined; this.sampleRun = undefined;
    this.gm = []; this.gmAt = this.gmSequence = undefined; this.gmCount = this.gmDropped = 0; this.controlEvents = []; this.droppedControlEvents = 0; this.stopRequested = false;
    if (this.ramPolicy.persistServo) { const saved = await this.port.call<unknown>('loadServoConfig'); if (saved) this.servoConfig = validateAppServo(saved); }
    this.control = undefined; this.origin = this.frameAt = this.controlAt = this.sampleAt = undefined;
    this.shutdownError = unresolved ? previous.shutdown ?? 'Previous cleanup is unconfirmed. Stop the reconnected device before starting.' : undefined;
    this.renewalError = this.saveError = undefined; this.continuous = false; this.ppsInputSequence = 0; this.gnss = { ...this.emptyGNSS(), mayOwnRX: previous.gnss.mayOwnRX }; this.gnssAt = this.gnssRXAt = undefined;
    if (unresolved) await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    this.timer = setInterval(() => void this.poll(), 40); await this.poll();
  }
  private async poll() {
    if (!this.epoch || this.polling) return;
    this.polling = true; const epoch = this.epoch;
    try {
      const batch = await this.port.call<{ connected: boolean; chunks: number[][]; overflow: number; reason?: string; screenAwake?: boolean }>('poll', { epoch });
      if (epoch !== this.epoch) return;
      this.screenAwake = batch.screenAwake === true;
      if (!batch.connected) throw fail(batch.reason || 'USB timing connection closed. Reconnect Time Stick.');
      if (batch.overflow) { this.framer.clear(); throw fail('USB receive queue overflowed. The timing session was stopped.'); }
      for (const bytes of batch.chunks) for (const frame of this.framer.feed(Uint8Array.from(bytes))) this.receive(frame);
      await this.port.call('pulse', { epoch });
      if (epoch === this.epoch && !this.busy && !this.ramBusy && !this.stopRequested) {
        if (this.mayOwn && this.continuous && this.now() >= this.nextRenew) void this.renew();
        else if (this.gnss.mayOwnRX && this.now() >= this.gnssNextRenew) void this.renewGNSS();
        else if (this.servo && this.mayOwn) void this.correct();
        else if (!(this.commandProfile === 4 && this.mayOwn) && this.address && !this.gnss.mayOwnRX && (!this.mayOwn || !this.continuous) && this.controlAt !== undefined && this.now() - this.controlAt > 1000) void this.command(1).catch(() => undefined);
      }
    } catch (e) {
      if (epoch === this.epoch) {
        this.shutdownError ??= String(e); if (this.servo) this.servoStatus = { ...this.servoStatus, state: 'failed', error: String(e) }; this.servo = undefined; this.pending?.reject(fail(String(e))); this.clearPending();
        await this.port.call('close', { epoch }).catch(() => undefined);
        if (this.epoch !== epoch) return;
        this.epoch = null; this.screenAwake = false; if (this.timer) clearInterval(this.timer); await this.save();
      }
    } finally { this.polling = false; }
  }
  private receive(wire: Uint8Array) {
    if (this.pending) { const v = this.pending.accept(wire); if (v !== null) { const p = this.pending; this.clearPending(); p.resolve(v as never); } }
    const automatic = this.commandProfile === 5 && this.mayOwn && this.control?.armed === true;
    if (automatic) {
      const status = timingReply(wire);
      if (status?.nonce === this.nonce && status.mac === this.address && status.control.sequence === this.control!.sequence &&
          status.control.operation === this.control!.operation && status.control.generation === this.control!.generation &&
          status.control.result === 0 && status.control.armed && ['PI', 'HardwareGM'].includes(status.control.profile)) {
        this.control = status.control; this.controlAt = this.now();
      }
    }
    const at = this.now(), gm = grandmasterTelemetry(wire);
    if (gm) {
      if (this.control && gm.domain !== this.control.domain || this.address && gm.mac !== this.address || !automatic && this.control && this.control.profile !== 'HardwareGM' || this.control?.dualRoleSupported && gm.generation !== this.control.generation) return;
      if (automatic && this.electedRole !== 'grandmaster') this.gmSequence = undefined;
      if (this.gmSequence !== undefined) { const delta = (gm.sequence - this.gmSequence) >>> 0; if (!delta || delta >= 0x80000000) return; }
      if (automatic) this.electedRole = 'grandmaster';
      this.gmSequence = gm.sequence; this.gmAt = this.frameAt = at; this.address = gm.mac; this.frames++; this.gmCount++;
      this.origin ??= at; this.gm.push({ ...gm, relativeSeconds: (at - this.origin) / 1000, receivedAt: new Date().toISOString() });
      if (this.gm.length > 12000) { this.gm.shift(); this.gmDropped++; } return;
    }
    const row = telemetry(wire);
    if (row) {
      if (this.control && row.record.domain !== this.control.domain || this.address && this.address !== row.record.mac || !automatic && this.control?.profile === 'HardwareGM' || this.control?.dualRoleSupported && row.record.generation !== this.control.generation) return;
      if (automatic && (row.record.kind === 'exchange' || this.electedRole === 'grandmaster')) this.electedRole = 'follower';
      this.address = row.record.mac; this.frames++; this.frameAt = at; this.records.push(row.record); if (this.records.length > 64) this.records.shift();
      if (row.record.kind !== 'exchange') return;
      const key = hex(row.raw.slice(4, 16)) + hex(row.raw.slice(26, 70)), fingerprint = hex(row.raw.slice(26));
      const previous = this.fingerprints.get(key);
      if (previous) { if (previous === fingerprint) this.repeated++; else this.conflicts++; return; }
      this.origin ??= at; this.sampleAt = at; this.unique++;
      if (this.sampleRun?.generation !== row.record.generation) this.sampleRun = { generation: row.record.generation, startedAt: at };
      this.servoSample = { ...row.record, relativeSeconds: (at - this.origin) / 1000,
        runElapsedSeconds: (at - this.sampleRun!.startedAt) / 1000, receivedAt: new Date().toISOString(), receivedMonotonicNanoseconds: String(Math.floor(at * 1e6)) };
      this.samples.push(this.servoSample);
      this.fingerprints.set(key, fingerprint); this.keys.push(key);
      if (this.samples.length > 12000) { this.samples.shift(); this.fingerprints.delete(this.keys.shift()!); this.dropped++; }
      return;
    }
    const chunk = gnssChunk(wire, this.ioVersion);
    if (chunk && this.gnss.active && chunk.mac === this.address && chunk.generation === this.gnss.generation && chunk.sequence > this.gnssSeq && chunk.offset >= this.gnssOffset) {
      const discontinuity = chunk.offset !== this.gnssOffset || !!chunk.flags; this.gnssSeq = chunk.sequence; this.gnssOffset = chunk.offset + chunk.bytes.length; this.gnssRXAt = at;
      const chunks = [...this.gnss.chunks, { sequence: chunk.sequence, deviceSequence: chunk.sequence, bytesBase64: base64(chunk.bytes), receivedMonotonicMilliseconds: at, discontinuity }];
      let dropped = this.gnss.clientDroppedBytes;
      if (chunks.length > 256) dropped += unbase64(chunks.shift()!.bytesBase64).length;
      this.gnss = { ...this.gnss, chunks, clientDroppedBytes: dropped, overflow: this.gnss.overflow || discontinuity, counterSaturated: !!(chunk.flags & 2) };
    }
  }
  private clearPending() { if (this.pending) clearTimeout(this.pending.timer); this.pending = undefined; }
  private async exchange<T>(wire: Uint8Array, accept: (b: Uint8Array) => T | null, timeout = 1500, timeoutError = () => new TimingTimeout('Time Stick acknowledgment timed out.'), write = { method: 'write', args: {} as Record<string, unknown> }): Promise<T> {
    const epoch = this.epoch; if (!epoch || this.pending) throw fail('USB command lane is unavailable.');
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => { this.clearPending(); reject(timeoutError()); }, timeout);
      this.pending = { accept, resolve, reject, timer };
      void this.port.call(write.method, { ...write.args, epoch, bytes: Array.from(wire) }).catch(e => { if (this.pending?.timer === timer) { this.clearPending(); reject(e); } });
    });
  }
  private async safety(timing: boolean, gnss: boolean) {
    const frames: number[][] = [], address = addressBytes(this.address!);
    // Reserve the next sequence for native emergency Stop. Clock corrections replace this guard before using the reserved sequence.
    if (timing) frames.push(Array.from(timingCommand(this.nonce, this.sequence + 1, 3, address, false, 0, { profile: this.commandProfile })));
    if (gnss) frames.push(Array.from((this.ioVersion === 6 ? ioCommand : gnssCommand)(this.nonce, this.sequence + 1, 3, address)));
    await this.port.call('guard', { epoch: this.epoch, frames });
  }
  private async timing(op: number, extended = false, options: { rate?: number; correction?: number; sampleToken?: number; domain?: number } = {}) {
    if (op === 2 || op === 3) {
      this.resetClockPTM();
      // Starting and stopping timing reset the firmware's shared I/O owner.
      this.gnssAt = undefined;
    }
    const sequence = this.next(), address = this.address!, generation = this.control?.generation ?? 0;
    const profile = op === 1 || op === 11 ? 1 : op === 2 ? this.selectedRole === 'automatic' ? 5 : this.selectedRole === 'grandmaster' ? 2 : this.servoSupported && !this.onboardServo ? 3 : 1 : this.commandProfile;
    const wire = timingCommand(this.nonce, sequence, op, addressBytes(address), extended, [4, 7].includes(op) ? generation : 0, { ...options, profile });
    this.commandProfile = op === 1 ? this.commandProfile : profile;
    if (op === 2) this.mayOwn = true;
    await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    const accept = (b: Uint8Array) => {
      const r = timingReply(b); if (!r || r.nonce !== this.nonce || r.mac !== address || r.control.sequence !== sequence || r.control.operation !== op) return null;
      if (this.control?.dualRoleSupported && !r.control.dualRoleSupported || op === 2 && r.control.result === 0 && (profile === 5 ? ![1, 2].includes(r.raw[11]) : r.raw[11] !== profile)) return null;
      if (![1, 2, 3].includes(op) && this.control && (profile === 5 ? ![1, 2].includes(r.raw[11]) : r.control.profile !== this.control.profile)) return null;
      return r.control;
    };
    let reply: MIDIControlStatus;
    try { reply = await this.exchange(wire, accept, op === 7 ? 250 : 1500); }
    catch (e) {
      // A dropped Identify reply can be retried without starting a run or changing the clock.
      if (![1, 4, 7].includes(op) || !(e instanceof TimingTimeout)) throw e;
      reply = await this.exchange(wire, accept, op === 7 ? 750 : 1500);
    }
    if (op === 7 && reply.result === 4) throw new StaleCorrection('A newer measurement arrived before the correction.');
    const previous = this.controlEvents.at(-1);
    // Repeated status queries should not evict Start, Stop, or errors from the run report.
    const unchangedProbe = (op === 1 || op === 4) && previous?.operation === op &&
      !reply.result && !reply.error && !previous.result && !previous.error &&
      previous.phase === reply.phase && previous.generation === reply.generation &&
      previous.armed === reply.armed && previous.profile === reply.profile && previous.domain === reply.domain &&
      previous.nominalAndBuffersRestored === reply.nominalAndBuffersRestored;
    if (op !== 7 && !unchangedProbe) {
      this.controlEvents.push({ ...reply, receivedAt: new Date().toISOString() });
      if (this.controlEvents.length > 256) {
        this.controlEvents.shift();
        this.droppedControlEvents++;
      }
    }
    if ([4, 7].includes(op) && (reply.generation !== generation || !reply.armed || reply.error)) {
      if (op === 4 && reply.error === 2) throw fail('PTP startup timed out. Check the Time Stick Ethernet cable, link speed, and switch port.');
      if (reply.error) throw fail(`PTP stopped with firmware error ${reply.error}.`);
      throw fail('PTP lease generation changed or the run stopped.');
    }
    const firstControl = !this.control; this.control = reply; this.controlAt = this.now();
    if (reply.result !== 0 || reply.error) throw fail(`Time Stick rejected operation (${reply.result}, firmware error ${reply.error}).`);
    this.commandProfile = this.commandProfile === 5 && reply.armed ? 5 : reply.profile === 'HostClock' ? 4 : reply.profile === 'HardwareGM' ? 2 : reply.profile === 'AppServo' ? 3 : 1;
    if (op === 1 && firstControl) this.selectedRole = reply.profile === 'HardwareGM' ? 'grandmaster' : this.selectedRole;
    if (op === 5) { this.rateHz = reply.exchangeRateHz; this.rateSupported = true; }
    if (!reply.armed && [0, 9].includes(reply.phase) && reply.nominalAndBuffersRestored) {
      this.mayOwn = false; this.continuous = false; this.servo = undefined;
      if (this.servoStatus.generation !== undefined && this.servoStatus.state !== 'failed') this.servoStatus.state = 'stopped';
    }
    if (op === 3 && this.gnss.mayOwnRX) {
      // Confirm I/O cleanup independently, after reclaiming its reset owner.
      // Keep the emergency guard if either acknowledgement is missing.
      await this.gnssSend(1);
      if (this.gnss.mayOwnRX) await this.gnssSend(3);
      if (this.gnss.mayOwnRX) throw fail('Stop did not confirm PPS and serial restoration.');
    }
    await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    return reply;
  }
  private idle() {
    if (this.busy || this.ramBusy || !this.epoch || !this.address || this.mayOwn || this.gnss.mayOwnRX || this.shutdownError || !this.control || this.control.armed || this.control.error || !this.control.nominalAndBuffersRestored || ![0, 9].includes(this.control.phase) || this.controlAt === undefined || this.now() - this.controlAt >= 2000 || this.frameAt === undefined || this.now() - this.frameAt >= 2000) throw fail('Refresh controls and confirm Time Stick is idle before changing settings.');
  }
  async selectRole(role: MIDIRoleSelection) {
    this.idle(); if (!(role === 'automatic' ? this.automaticRoleSupported : ['follower', 'grandmaster'].includes(role)) || !this.control?.dualRoleSupported) throw fail('This firmware does not support role selection.');
    this.selectedRole = role; return this.status();
  }
  async domain(value: number) {
    this.idle();
    if (!Number.isInteger(value) || value < 0 || value > 256) throw fail('Enter a PTP domain from 0 to 255.');
    if (value !== 256 && !this.domainSupported) throw fail('Configurable PTP domains require firmware 75.');
    this.busy = true;
    if (value !== 256) this.domainUnconfirmed = true;
    try {
      try {
        const reply = await this.timing(11, false, { domain: value });
        if (!reply.domainSupported || value !== 256 && reply.domain !== value) throw fail('The device did not confirm the requested PTP domain. Start is blocked until the domain is checked.');
        this.domainSupported = true; this.domainUnconfirmed = false;
      } catch (e) {
        if (value !== 256 || !(e instanceof TimingTimeout)) throw e;
        await this.timing(1); this.domainSupported = false;
      }
      return this.status();
    } finally { this.busy = false; }
  }
  async rate(hz: number) {
    this.idle(); if (![0, 1, 2, 4].includes(hz)) throw fail('Select 1, 2 or 4 exchanges per second.'); this.busy = true;
    try {
      try { const r = await this.timing(5, false, { rate: hz }); if (hz && r.exchangeRateHz !== hz) throw fail('The device did not confirm the requested PTP rate.'); }
      catch (e) { if (hz !== 0 || !(e instanceof TimingTimeout)) throw e; await this.timing(1); this.rateSupported = false; this.rateHz = undefined; }
      return this.status();
    } finally { this.busy = false; }
  }
  useOnboardServo() {
    this.idle();
    this.onboardServo = true; this.customServo = undefined;
  }
  async configureCustomServo(servo: CustomServo) {
    return this.configureHostServo(customServoConfig(servo), { ...servo, name: servo.name.trim() });
  }
  async configureServo(value: AppServoConfig | Record<string, never>) {
    return this.configureHostServo(Object.keys(value).length ? validateAppServo(value) : undefined);
  }
  private async configureHostServo(proposed?: AppServoConfig, custom?: CustomServo) {
    this.idle(); this.busy = true;
    try {
      if (this.servoSupported === undefined) {
        try { const r = await this.timing(6); if (!r.appServoSupported) throw fail('App servo support was not confirmed.'); this.servoSupported = true; }
        catch (e) { if (!(e instanceof TimingTimeout)) throw e; await this.timing(1); this.servoSupported = false; }
      }
      if (proposed) {
        if (!this.servoSupported) throw fail('Load timing firmware with app servo support before applying these settings.');
        if (this.ramPolicy.persistServo && !custom) await this.port.call('saveServoConfig', { config: proposed });
        this.servoConfig = proposed;
        this.customServo = custom;
        this.onboardServo = false;
      }
      return this.status();
    } finally { this.busy = false; }
  }
  async command(op: 1 | 2 | 3): Promise<MIDIControlStatus> {
    if (op === 3 && !this.ramBusy && this.epoch) {
      this.stopRequested = true; const epoch = this.epoch, deadline = this.now() + 4000;
      while (this.busy && this.epoch === epoch && this.now() < deadline) await new Promise(resolve => setTimeout(resolve, 20));
      if (this.epoch !== epoch) throw fail('USB connection closed before Stop. Hardware cleanup is unconfirmed.');
    }
    if (this.busy || this.ramBusy || !this.epoch || !this.address) throw fail('Wait for the current device operation and telemetry.');
    this.busy = true; let attemptedStart = false;
    try {
      let customAlgorithm;
      if (op === 2) {
        if (this.gnss.mayOwnRX || this.mayOwn || this.shutdownError) throw fail('Stop the active session before starting PTP.');
        if (this.domainUnconfirmed) throw fail('Check the PTP domain before starting. The previous change was not confirmed.');
        const status = await this.timing(1, true); this.continuous = !!status.continuousSupported;
        if (!this.continuous) await this.timing(1);
        if (status.armed || ![0, 9].includes(status.phase) || status.error || !status.nominalAndBuffersRestored) throw fail('The device has not confirmed an idle, restored clock.');
        if (this.selectedRole === 'automatic' && (!this.automaticRoleSupported || !status.dualRoleSupported)) throw fail('Automatic role requires firmware 74.');
        this.electedRole = this.selectedRole === 'automatic' ? 'listening' : undefined;
        if (this.selectedRole === 'grandmaster' && !status.hardwareGrandmasterSupported) throw fail('The firmware does not support the selected grandmaster role.');
        if (this.customServo) {
          if (this.selectedRole !== 'follower') throw fail('Custom servos require the follower role.');
          customAlgorithm = this.customServo.create();
          if (!customAlgorithm || typeof customAlgorithm.propose !== 'function' ||
              customAlgorithm.acknowledge !== undefined && typeof customAlgorithm.acknowledge !== 'function') {
            throw fail('The custom servo factory did not provide a valid algorithm.');
          }
        }
        if (this.frameAt === undefined || this.now() - this.frameAt >= 2000) throw fail('Wait for fresh Time Stick telemetry before Start.');
      }
      const useContinuous = op === 2 && this.continuous;
      attemptedStart = op === 2;
      let reply = await this.timing(op, op === 1 || useContinuous);
      if (op === 1) { this.continuous = !!reply.continuousSupported; if (!this.continuous) reply = await this.timing(1); }
      if (op === 2) {
        // Start can be acknowledged before the firmware poll loop advances from phase 0.
        if (!reply.armed || ![0, 1, 2].includes(reply.phase) || !reply.generation) throw fail('Start was not armed.');
        this.continuous = useContinuous; this.nextRenew = this.now() + 3000; this.stopRequested = false; this.gmSequence = undefined;
        this.renewalError = undefined; this.servoStatus = { state: 'idle' };
        if (customAlgorithm && reply.profile !== 'AppServo') throw fail('The device did not activate host servo mode.');
        if (reply.profile === 'AppServo') {
          const customServoName = this.customServo?.name;
          this.servo = new AppServoEngine(this.servoConfig, customAlgorithm); this.servoOrigin = undefined; this.servoToken = undefined; this.servoSample = undefined; this.servoStartedAt = this.now();
          this.servoStatus = { state: 'waiting', customServoName, generation: reply.generation, acknowledgedCorrections: 0 };
          this.servoRuns.push({ generation: reply.generation, config: { ...this.servoConfig }, ...(customServoName ? { customServoName } : {}), recordsLock: true }); if (this.servoRuns.length > 240) this.servoRuns.shift();
        }
      }
      if (op === 3) { if (this.mayOwn) throw fail('Stop did not confirm hardware restoration.'); this.shutdownError = this.renewalError = undefined; this.servo = undefined; await this.save(); }
      return reply;
    } catch (e) {
      if (attemptedStart && this.mayOwn) {
        // An uncertain Start must not renew itself or leave an uncontrolled run active.
        this.continuous = false; this.servo = undefined;
        try {
          await this.timing(3);
          if (this.mayOwn) throw fail('Stop did not confirm hardware restoration.');
          await this.save();
        } catch (stop) {
          this.shutdownError = String(stop);
          await this.port.call('close', { epoch: this.epoch }).catch(() => undefined);
        }
      }
      if (op === 3) this.shutdownError = String(e); throw e;
    }
    finally { this.busy = false; if (op === 3) this.stopRequested = false; }
  }
  private async correct() {
    const engine = this.servo, row = this.servoSample;
    if (!engine || !this.mayOwn || this.stopRequested) return;
    // Firmware allows 15 seconds for Ethernet negotiation. Once samples arrive,
    // retain the tighter two-second limit instead of restarting the startup grace.
    const sampled = row?.generation === this.control?.generation && this.sampleAt !== undefined && this.sampleAt >= this.servoStartedAt;
    const expired = sampled ? this.now() - this.sampleAt! >= 2000 : this.now() - this.servoStartedAt >= 20000;
    if (!expired && (!row || row.generation !== this.control?.generation || this.sampleAt === undefined || this.now() - this.sampleAt >= 1000)) return;
    const token = row ? (row.syncSequence! + row.delaySequence! * 65536) >>> 0 : undefined;
    if (!expired && token === this.servoToken) return;
    this.busy = true;
    try {
      if (expired) throw fail('App servo measurements stopped. Stopping the timing run.');
      if (!row?.t3 || row.offsetNanoseconds === undefined) throw fail('App servo hardware timestamp is missing.');
      this.servoToken = token; this.servoOrigin ??= BigInt(row.t3.seconds);
      const time = Number(BigInt(row.t3.seconds) - this.servoOrigin) + row.t3.nanoseconds / 1e9;
      const proposed = engine.fork(), ppb = proposed.propose(time, row.offsetNanoseconds, 1 / (this.rateHz ?? 1), 2, row);
      const reply = await this.timing(7, false, { correction: ppb, sampleToken: token });
      proposed.acknowledge(reply.acknowledgedCorrectionPPB!, reply.addend!, reply.applicationDelayNs!);
      const withinThreshold = proposed.goodSamples >= this.servoConfig.lockSamples;
      const run = this.servoRuns.at(-1);
      if (withinThreshold && run && run.generation === reply.generation && run.firstLockSeconds === undefined) {
        this.servoRuns = [...this.servoRuns.slice(0, -1), { ...run, firstLockSeconds: row.relativeSeconds }];
      }
      this.servo = proposed; this.servoStatus = { ...this.servoStatus, state: 'running', generation: reply.generation, acknowledgedCorrections: (this.servoStatus.acknowledgedCorrections ?? 0) + 1, correctionPpb: ppb, withinThreshold };
      this.servoEvents.push({ generation: reply.generation, syncSequence: row.syncSequence, delaySequence: row.delaySequence, t3: row.t3, requestedPpb: ppb, acknowledgedPpb: reply.acknowledgedCorrectionPPB, addend: reply.addend, applicationDelayNs: reply.applicationDelayNs, offsetNanoseconds: row.offsetNanoseconds, commandSequence: reply.sequence });
      if (this.servoEvents.length > 12000) this.servoEvents.shift();
    } catch (e) {
      if (e instanceof StaleCorrection) return;
      this.servoStatus = { ...this.servoStatus, state: 'failed', error: String(e) }; this.servo = undefined;
      try { await this.timing(3); await this.save(); } catch (stop) { this.shutdownError = String(stop); await this.port.call('close', { epoch: this.epoch }).catch(() => undefined); }
    } finally { this.busy = false; }
  }
  private async renew() {
    this.busy = true;
    try { await this.timing(4, true); this.nextRenew = this.now() + 3000; }
    catch (e) { this.renewalError = String(e); this.servo = undefined; try { await this.timing(3); await this.save(); } catch (stop) { this.shutdownError = String(stop); await this.port.call('close', { epoch: this.epoch }).catch(() => undefined); } }
    finally { this.busy = false; }
  }
  private async sharedIOSend(op: number, value: number, options?: GNSSCommand) {
    const seq = this.next(), address = this.address!;
    const wire = ioCommand(this.nonce, seq, op, addressBytes(address), value, options);
    if ([2, 5, 6].includes(op)) this.gnss = { ...this.gnss, mayOwnRX: true, mayOwnIO: true };
    await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    if (op === 8) {
      const ptm = await this.exchange(wire, b => ioPTM(b, this.nonce, seq, address) ?? null);
      this.ioPTMAt = this.now(); return this.gnss = { ...this.gnss, ptm };
    }
    const b = await this.exchange(wire, frame => ioStatus(frame, this.nonce, seq, op, address), op === 1 ? 500 : 1500);
    const status = ioSnapshot(b, this.gnss, address);
    if (b[9] && !(op === 1 && status.availability === 'unsupported')) throw fail(`Time Stick rejected the I/O operation (${b[9]}).`);
    // Off retains the last connector and polarity in the device readback.
    const ppsMatches = (value & 3) === 0 ? b[48] === 0 : (b[48] | b[49] << 2 | b[50] << 3) === value;
    if ((op === 2 || op === 6) && (b[10] !== (op === 2 ? 1 : 3) || status.baudRate !== value || !status.generation) ||
        op === 3 && (b[10] || b[48] || status.leaseSeconds || status.pps?.fault) ||
        op === 4 && (!status.mayOwnIO || !status.leaseSeconds || value !== status.generation || status.pps?.fault) ||
        op === 5 && (!ppsMatches || status.pps?.fault) ||
        op === 7 && (b[10] !== 3 || b[76] > (options?.hex ?? '').replace(/\s/g,'').length / 2)) throw fail('Time Stick I/O readback did not match the request.');
    const pps = status.pps;
    let ppsHistory = this.gnss.ppsHistory;
    if (status.sharedControls && pps?.mode === 'input' && !pps.fault) {
      if (!ppsHistory || this.gnss.pps?.mode !== 'input' || op === 5 ||
          pps.observedCaptures < (ppsHistory.samples.at(-1)?.pulse ?? 0)) {
        ppsHistory = { id: `${this.sessionID}-${++this.ppsInputSequence}`, mac: address,
          connector: pps.connector, polarity: pps.polarity, samples: [] };
      }
      if (pps.captureFresh && pps.observedCaptures > (ppsHistory.samples.at(-1)?.pulse ?? 0) && pps.nanoseconds < 1e9) {
        const sample = { pulse: pps.observedCaptures, seconds: pps.seconds, nanoseconds: pps.nanoseconds };
        ppsHistory = { ...ppsHistory, samples: [...ppsHistory.samples.slice(-119), sample] };
      }
    }
    this.gnssAt = this.now(); this.gnss = { ...status, sessionID: this.sessionID, ppsHistory };
    await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    this.gnssNextRenew = this.now() + (pps?.mode === 'input' ? 350 : pps?.mode === 'output' ? 1000 : 3000);
    return this.gnss;
  }
  private async gnssSend(op: number, value = 0, options?: GNSSCommand) {
    if (this.ioVersion === 6) return this.sharedIOSend(op, value, options);
    const seq = this.next(), address = this.address!, wire = gnssCommand(this.nonce, seq, op, addressBytes(address), value);
    if (op === 2) this.gnss = { ...this.gnss, mayOwnRX: true };
    await this.safety(this.mayOwn, this.gnss.mayOwnRX);
    const reply = await this.exchange(wire, b => { const r = gnssReply(b); return r && r.nonce === this.nonce && r.sequence === seq && r.op === op && r.mac === address ? r : null; });
    if (op === 4 && reply.generation !== this.gnss.generation) throw fail('GNSS lease generation changed.');
    this.gnssAt = this.now();
    this.gnss = { ...this.gnss, availability: reply.supported ? 'available' : 'unsupported', active: reply.phase === 1, supportedBaudRates: reply.supported ? baudRates : [], framing: '8N1', baudRate: reply.baud, rxBytes: reply.rxBytes, droppedBytes: reply.dropped, generation: reply.generation, mac: address, sessionID: this.sessionID,
      mayOwnRX: reply.phase === 0 && reply.result === 0 ? false : this.gnss.mayOwnRX };
    if (reply.result !== 0 && reply.supported) throw fail(`GNSS request rejected (${reply.result}).`);
    await this.safety(this.mayOwn, this.gnss.mayOwnRX); this.gnssNextRenew = this.now() + 3000;
    return this.gnss;
  }
  async gnssCommand(options: GNSSCommand) {
    if (this.busy || this.ramBusy || !this.epoch || !this.address) throw fail('Wait for the current device operation and telemetry.');
    const op = ioOperations[options.operation];
    if (!op) throw fail('Unknown shared I/O operation.');
    if (this.mayOwn && this.ioVersion !== 6) throw fail('Stop PTP before configuring legacy GNSS.');
    if (op === 5 && options.mode !== 'off' && (!this.mayOwn || !this.control?.armed || this.control.phase !== 2 || this.control.error)) {
      throw fail('Start PTP and wait for the hardware clock before applying PPS.');
    }
    this.busy = true;
    try {
      if (op === 1 && this.ioVersion === 6 && !this.gnss.mayOwnRX && this.gnss.availability === 'unknown') {
        try { return await this.gnssSend(1); }
        catch (e) { if (!(e instanceof TimingTimeout)) throw e; this.ioVersion = 5; }
      }
      if (this.ioVersion === 5 && op > 4) throw fail('Check shared I/O support with firmware 73.1 before using this control.');
      if (this.ioVersion === 6 && [2, 5, 6, 7, 8].includes(op)) {
        if (this.gnssAt === undefined || this.now() - this.gnssAt >= 3000) await this.gnssSend(1);
        if (!this.gnss.sharedControls || this.gnss.pps?.fault) throw fail('Time Stick shared I/O is unavailable.');
        if ([2, 6].includes(op) && this.gnss.serialMode !== 'off') throw fail('Stop the serial session before changing direction.');
        if (op === 7 && (!this.gnss.mayOwnIO || this.gnss.serialMode !== 'tx')) throw fail('Start serial transmit before sending bytes.');
      }
      if (op === 2) {
        if (this.ioVersion === 5 && this.gnss.mayOwnRX) throw fail('GNSS is already active.');
        this.gnssSeq = this.gnssOffset = 0; this.gnss = { ...this.gnss, chunks: [], clientDroppedBytes: 0, overflow: false };
      }
      const value = op === 5 ? ppsValue(options) : [2, 6].includes(op) ? options.baudRate ?? 9600 : 0;
      return await this.gnssSend(op, value, options);
    } finally { this.busy = false; }
  }
  private async renewGNSS() {
    this.busy = true;
    try { await this.gnssSend(4, this.gnss.generation); }
    catch (e) { this.gnss = { ...this.gnss, error: String(e) }; try { await this.gnssSend(3); } catch { await this.port.call('close', { epoch: this.epoch }).catch(() => undefined); } }
    finally { this.busy = false; }
  }
  status(): MIDITimingStatus {
    const age = (n: number | undefined) => n === undefined ? undefined : Math.max(0, this.now() - n) / 1000;
    return { domainSupported: this.domainSupported, screenAwake: this.screenAwake, selectedRole: this.selectedRole, automaticRoleSupported: this.automaticRoleSupported, electedRole: this.commandProfile === 5 && this.mayOwn ? this.electedRole : undefined, exchangeRateHz: this.rateHz, exchangeRateSupported: this.rateSupported, appServo: { ...this.servoStatus, config: { ...this.servoConfig }, availability: this.servoSupported === undefined ? 'unchecked' : this.servoSupported ? 'available' : 'unsupported' }, appServoRuns: this.servoRuns, controlEvents: this.controlEvents, grandmaster: { latest: this.gm.at(-1), snapshots: this.gm.slice(-600), uniqueSnapshots: this.gmCount, repeatedSnapshots: 0, droppedSnapshots: this.gmDropped, ageSeconds: age(this.gmAt) }, connected: !!this.epoch, receiving: !!this.epoch && this.frameAt !== undefined && age(this.frameAt)! < 2, sourceName: this.sourceName, ageSeconds: age(this.frameAt), frames: this.frames, records: this.records, commandsSupported: !!this.control, commandPortAvailable: !!this.epoch, commandBusy: this.busy || this.ramBusy, control: this.control, controlAgeSeconds: age(this.controlAt), continuousNegotiated: this.continuous, continuousRun: this.continuous && this.mayOwn,
      mayOwnActiveRun: this.mayOwn, shutdownError: this.shutdownError, renewalError: this.renewalError, sessionID: this.sessionID, uniqueExchanges: this.unique, repeatedMeasurements: this.repeated, conflictingMeasurements: this.conflicts, droppedExchanges: this.dropped, lastMeasurementAgeSeconds: age(this.sampleAt), exchanges: this.samples.slice(-600), reportAvailable: !!this.samples.length, saveError: this.saveError, gnss: { ...this.gnss,
      ...(this.gnss.pps ? { pps: { ...this.gnss.pps, captureAgeSeconds: this.gnss.pps.captureAgeSeconds + (age(this.gnssAt) ?? 0),
        captureFresh: this.gnss.pps.captureFresh && this.gnss.pps.captureAgeSeconds + (age(this.gnssAt) ?? 0) <= 2.5 } } : {}),
      ...(this.gnss.ptm ? { ptm: { ...this.gnss.ptm, ageSeconds: age(this.ioPTMAt) ?? 0 } } : {}),
      statusAgeSeconds: age(this.gnssAt), lastRXAgeSeconds: age(this.gnssRXAt) } };
  }
  runReport() {
    return {
      schemaVersion: 1, source: 'hardware', transport: 'USB MIDI telemetry',
      sessionID: this.sessionID, startedAt: this.startedAt, capturedAt: new Date().toISOString(),
      sourceName: this.sourceName, frames: this.frames, uniqueExchanges: this.unique,
      repeatedMeasurements: this.repeated, conflictingMeasurements: this.conflicts, droppedExchanges: this.dropped,
      synchronizationLockVerified: false, mayOwnActiveRun: this.mayOwn,
      hardwareShutdownVerified: !this.mayOwn && this.control?.nominalAndBuffersRestored === true &&
        !this.control.armed && !this.control.error && !this.shutdownError,
      referenceTimestampProvenance: 'Reported by peer; hardware accuracy not established',
      timeAxis: 'Host monotonic receipt of unique completed exchanges, not packet arrival time',
      deviceMAC: this.address, firmwareRole: this.gm.length ? 'DualRole' : undefined, selectedRole: this.selectedRole,
      shutdownError: this.shutdownError, renewalError: this.renewalError, servoError: this.servoStatus.error,
      samples: this.samples.slice(), appServoRuns: this.servoRuns.slice(), appServoEvents: this.servoEvents.slice(),
      controlEvents: this.controlEvents.slice(), droppedControlEvents: this.droppedControlEvents,
      grandmaster: { snapshots: this.gm.slice(), uniqueSnapshots: this.gmCount, repeatedSnapshots: 0, droppedSnapshots: this.gmDropped },
    };
  }
  exportRun() {
    return { fileName: `timestick-${this.sessionID}.json`, json: JSON.stringify(this.runReport()) };
  }
  private async save() { if (!this.samples.length && !this.gm.length) return; try { await this.port.call('saveRun', { id: this.sessionID, json: this.exportRun().json }); } catch (e) { this.saveError = String(e); } }
  savedRuns() { return this.port.call<MIDISavedRun[]>('savedRuns'); }
  readRun(id: string) { return this.port.call<{ fileName: string; json: string }>('readRun', { id }); }
  async disconnect() {
    if (this.ramBusy) { this.ramCancelled = true; throw fail('Cancel the RAM operation before disconnecting.'); }
    const epoch = this.epoch; this.stopRequested = true;
    try {
      const deadline = this.now() + 4000;
      while (this.busy && this.epoch === epoch && this.now() < deadline) await new Promise(resolve => setTimeout(resolve, 20));
      if (this.epoch !== epoch) return;
      if (this.busy) {
        this.shutdownError = 'USB command did not finish before disconnect. Hardware cleanup is unconfirmed.';
        await this.port.call('close', { epoch }); return;
      }
      await this.disconnectIdle();
    } finally { this.stopRequested = false; }
  }
  private async disconnectIdle() {
    if (!this.epoch) return;
    try { if (this.mayOwn) await this.command(3); if (this.gnss.mayOwnRX) await this.gnssCommand({ operation: 'stop' }); }
    catch (e) { this.shutdownError = String(e); }
    const epoch = this.epoch; this.epoch = null; this.screenAwake = false; if (this.timer) clearInterval(this.timer); this.clearPending();
    await this.port.call('close', { epoch }); await this.save(); this.gnss = { ...this.emptyGNSS(), mayOwnRX: this.gnss.mayOwnRX };
  }
  async selectBootTiming(mac: string, serial: string) {
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX || !this.epoch) throw fail('An idle MIDI connection is required for Timing mode.');
    if (!/^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(mac) || !/^[A-Za-z0-9_.-]{1,31}$/.test(serial)) throw fail('Invalid Time Stick identity.');
    const owner = await this.id(), op = 27;
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX || !this.epoch) throw fail('The MIDI connection became busy.');
    this.busy = true;
    try {
      const raw = await this.exchange(updatePacket(false, op, 1, owner, addressBytes(mac)),
        wire => updateReply(wire, false, op, 1, owner), 1600,
        () => new TimingTimeout('Timing selection was not acknowledged. Connect again when the Ethernet adapter returns.'),
        { method: 'writeBootTiming', args: {} });
      if (raw.length !== 172 || uint(raw, 0, 2) || hex(raw.slice(20, 26)) !== mac.replaceAll(':', '') ||
          String.fromCharCode(...raw.slice(26, 58)).replace(/\0+$/, '') !== serial) throw fail('Time Stick refused Timing mode or returned a different identity.');
    } finally { this.busy = false; }
  }
  async firmwareExchange(op: number, request: number, owner: string, encoded: string) {
    // Empty until an independently qualified recovery build is shipped. Enforced again in each OS adapter.
    if (![1, 2].includes(op)) throw fail('Persistent installation requires a qualified recovery updater.');
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX) throw fail('Stop timing and GNSS before firmware discovery.');
    this.busy = true;
    try { return base64(await this.exchange(updatePacket(false, op, request, owner, unbase64(encoded, 384)), b => updateReply(b, false, op, request, owner))); }
    finally { this.busy = false; }
  }
  async prepareSignedFirmwareUpdate(serial: string, mac: string, transfer: string, containerBase64: string) {
    const info = await this.firmwareInfo();
    if (info.status !== 'available' || info.device.serial !== serial || info.device.mac !== mac) throw fail('The selected firmware device changed.');
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX) throw fail('Stop timing and GNSS before firmware installation.');
    this.busy = true;
    try { return await this.port.call<{ token: string; serial: string; mac: string; packageSHA256: string; recoveryImageSHA256: string }>('prepareSignedUpdate', { epoch: this.epoch, serial, mac, transfer, containerBase64 }); }
    finally { this.busy = false; }
  }
  async signedFirmwareExchange(token: string, op: number, request: number, owner: string, encoded: string) {
    if ([1, 2].includes(op)) return this.firmwareExchange(op, request, owner, encoded);
    const info = await this.firmwareInfo();
    if (info.status !== 'available') throw fail('Refresh the connected firmware status before continuing.');
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX) throw fail('Stop timing and GNSS before firmware installation.');
    this.busy = true;
    try { return base64(await this.exchange(updatePacket(false, op, request, owner, unbase64(encoded,384)),
      b => updateReply(b,false,op,request,owner),5000,
      () => new TimingTimeout('Firmware acknowledgement timed out. Inspect saved progress before continuing.'),
      { method: 'writeSigned', args: { token } })); }
    finally { this.busy = false; }
  }
  async includedFirmwareExchange(serial: string, mac: string, op: number, request: number, owner: string, encoded: string) {
    if ([1, 2].includes(op)) return this.firmwareExchange(op, request, owner, encoded);
    // Obtain a device reply before every mutation. The native gate independently
    // matches that reply and permits only bytes from its authenticated firmware bundle.
    const info = await this.firmwareInfo();
    if (info.status !== 'available' || info.device.serial !== serial || info.device.mac !== mac) throw fail('The selected firmware device changed.');
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX) throw fail('Stop timing and GNSS before firmware installation.');
    this.busy = true;
    try {
      return base64(await this.exchange(updatePacket(false, op, request, owner, unbase64(encoded, 384)),
        b => updateReply(b, false, op, request, owner), 5000,
        () => new TimingTimeout('Firmware acknowledgement timed out. Inspect update status before continuing.'),
        { method: 'writeIncluded', args: { serial, mac } }));
    } finally { this.busy = false; }
  }
  async firmwareInfo() {
    try { const owner = await this.id(), body = unbase64(await this.firmwareExchange(1, 1, owner, ''), 384), unavailable = unavailableDeviceMAC(body);
      if (unavailable) {
        if (this.address && this.address !== unavailable) throw fail('Updater identity differs from telemetry.');
        return { status: 'unavailable' as const, reason: 'Persistent firmware updates are unavailable in this running image. Temporary timing firmware can still be used.' };
      }
      const device = deviceInfo(body, Date.now());
      if (this.address && this.address !== device.mac) throw fail('Updater identity differs from telemetry.'); this.address = device.mac;
      this.automaticRoleSupported = !!this.ramPolicy.automaticRole && device.model === 'TimeStick3' && device.hardwareRevision === 'V3' &&
        device.imageABI === 'tstk-rv32-app-v2' && ((device.imageVersion === '1.0.0-beta.74' && device.imageSHA256 === '7f70c3b0f38cb3ae5f92dfe509ff48cae42f83689ef75174c13cb8084b3619a6') || (device.imageVersion === '1.0.0-beta.75' && device.imageSHA256 === 'a59f3cebbaba26d8f437d9a610f5596228c8596aa89c3d5323a076159a54e5ff'));
      return { status: 'available' as const, device }; }
    catch (e) { return { status: 'unavailable' as const, reason: String(e) }; }
  }
  private sha = (b: Uint8Array) => this.port.call<string>('sha256', { bytesBase64: base64(b) });
  private prepareRAM(json: string) {
    const trust = this.ramPolicy.trust ?? ramFirmwareTrust(async bytes => {
      const digest = await this.sha(bytes);
      if (digest.length !== 64 || !/^[0-9a-f]{64}$/.test(digest)) throw fail('Invalid native RAM hash result.');
      return Uint8Array.from(digest.match(/../g)!, value => parseInt(value, 16));
    });
    return prepareRAMInput(json, this.sha, trust, this.ramPolicy.appVersion ?? '0.0.0');
  }
  async ramInspect(json: string) { return (await this.prepareRAM(json)).summary; }
  async ramInfo(id: number) {
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX || this.shutdownError) throw fail('Stop and resolve the current device session first.');
    this.ramBusy = true;
    let opened = false;
    try {
      opened = true; await this.connectIdle(id);
      const owner = await this.id(), request = 1;
      const device = await this.exchange(ramAuthPacket(1, request, owner), wire => {
        const reply = decodeRAMAuth(wire);
        return reply?.owner === owner && reply.request === request && reply.operation === 1 ? ramAuthDevice(reply.body) : null;
      }, 750);
      if (this.address && device.mac !== this.address) throw fail('The bootstrap identity differs from telemetry.');
      return { model: 'TimeStick3' as const, chip: 'AX88279A' as const, ...device };
    } finally { if (opened) await this.disconnectIdle(); this.ramBusy = false; }
  }
  ramStatus() { return this.ramProgress; }
  ramCancel() { this.ramCancelled = true; }
  async ramLoad(id: number, json: string, expected?: RAMLoadTarget) {
    if (expected !== undefined) requireRAMLoadTarget(expected);
    if (this.busy || this.ramBusy || this.mayOwn || this.gnss.mayOwnRX || this.shutdownError) throw fail('Stop and resolve the current device session first.');
    // Reserve the operation before asynchronous hashing or device open. A Cancel
    // during either step must not be reset when the new connection becomes ready.
    this.ramBusy = true; this.ramCancelled = false;
    const start = this.now(); let sequence = 0, began = false, activating = false, connected = false, connectionStarted = false;
    let owner = '', total = 0, authDeadline: number | undefined, previous = start;
    const active = () => {
      const instant = this.now(), elapsed = instant - start;
      if (this.ramCancelled || !Number.isFinite(elapsed) || instant < previous || elapsed < 0 || elapsed >= 55000 || (authDeadline !== undefined && instant >= authDeadline) || (connected && !this.epoch)) throw fail('RAM loading cancelled or expired.');
      previous = instant;
    };
    const send = async (op: number, body = new Uint8Array(), retry = false) => {
      const q = ++sequence, wire = updatePacket(true, op, q, owner, body), run = () => this.exchange(wire, b => updateReply(b, true, op, q, owner));
      let r: Uint8Array; try { r = await run(); } catch (e) { if (!retry) throw e; active(); r = await run(); }
      if (r.length !== (op === 1 ? 64 : 6) || r[0] !== 0) throw fail('RAM loader rejected the request.'); return r;
    };
    const progress = (phase: string, n: number) => { this.ramProgress = { phase, completedBytes: n, totalBytes: total }; };
    try {
      progress('checking-package', 0); active();
      const prepared = await this.prepareRAM(json); total = prepared.summary.bytes; active();
      if (expected && prepared.kind !== 'signed') throw fail('Selected-device loading requires a signed RAM package.');
      connectionStarted = true; await this.connectIdle(id); connected = true; active();
      if (expected && this.address && expected.mac !== this.address) throw fail('The connected Time Stick differs from the selected device.');
      owner = await this.id(); active();
      let image: Awaited<ReturnType<typeof ramImage>>;
      if (prepared.kind === 'signed') {
        const authorization = new RAMAuthorizationSession({ owner, now: this.now, cancelled: () => this.ramCancelled || !this.epoch,
          progress: (phase, done, bytes) => { this.ramProgress = { phase, completedBytes: done, totalBytes: bytes }; },
          exchange: async wire => {
            const q = decodeRAMAuth(wire, false)!;
            return this.exchange(wire, candidate => {
              const r = decodeRAMAuth(candidate);
              return r && r.owner === q.owner && r.request === q.request && r.operation === q.operation ? candidate : null;
            }, q.operation === 0x12 ? 5000 : 500, () => new RAMAuthTimeout('RAM authorization acknowledgement timed out.'));
          } });
        const handoff = await authorization.authorize(prepared.pkg, this.ramPolicy.appVersion ?? '0.0.0', { mac: expected?.mac ?? this.address, serial: expected?.serial });
        owner = handoff.owner; sequence = handoff.lastRequestID; authDeadline = handoff.deadlineMilliseconds;
        image = { manifest: Uint8Array.from(handoff.transferManifest), payload: Uint8Array.from(prepared.contents.payload), summary: { mac: handoff.device.mac,
          version: prepared.pkg.manifest.versionBytes, sha256: prepared.pkg.manifest.payloadSHA256, bytes: total, storage: 'ram' } };
        // TVR1 already owns this UUID after HANDOFF, even before its BEGIN.
        began = true;
      } else image = prepared.image;
      active(); progress('identifying', 0); const info = await send(1);
      if (info[1] || uint(info, 2) || hex(info.slice(6, 10)) !== '01008000' || hex(info.slice(10)) !== hex(image.manifest)) throw fail('The device bootstrap does not admit this exact RAM image.');
      active(); began = true; const begin = await send(2, image.manifest);
      if (begin[1] !== 1 || uint(begin, 2)) throw fail('RAM transfer did not start.');
      for (let at = 0; at < image.payload.length; at += 128) {
        active(); const end = Math.min(at + 128, image.payload.length), body = new Uint8Array(4 + end - at); put(body, 0, at); body.set(image.payload.slice(at, end), 4);
        const r = await send(3, body, true); if (r[1] !== 1 || uint(r, 2) !== end) throw fail('Unexpected committed RAM offset.'); progress('transferring', end);
      }
      active(); progress('verifying', image.payload.length); const verified = await send(4);
      if (verified[1] !== 2 || uint(verified, 2) !== image.payload.length) throw fail('RAM verification was not confirmed.');
      active(); progress('activating', image.payload.length); activating = true; const reply = await send(5);
      if (reply[1] !== 3 || uint(reply, 2) !== image.payload.length) throw fail('RAM activation was not confirmed.');
      progress('awaiting-reconnection', image.payload.length); return { ...image.summary, activationAcknowledged: true, bootVerified: false };
    } catch (e) {
      let cancelled = false; if (began && !activating && this.epoch) { try { cancelled = (await send(6))[1] === 4; } catch { /* Preserve uncertainty. */ } }
      if (!['handoff-unconfirmed', 'cancelled'].includes(this.ramProgress.phase)) progress(activating ? 'activation-unconfirmed' : cancelled ? 'cancelled' : 'failed', 0);
      throw activating ? fail('Activation was submitted but its outcome is unconfirmed. Reconnect and identify the device before continuing.') : e;
    } finally {
      // The bootstrap connection may have disappeared during activation. Retire
      // its session before allowing a new timing connection to take ownership.
      try { if (connectionStarted) await this.disconnectIdle(); } finally { this.ramBusy = false; }
    }
  }
}
