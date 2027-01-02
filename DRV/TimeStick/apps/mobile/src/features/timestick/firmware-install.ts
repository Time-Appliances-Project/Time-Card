import { firmwareDigest, firmwareIdentifier, type VerifiedFirmwarePackage } from './firmware-package';
import { FirmwareUpdateSession, type FirmwareDevice, type FirmwareRecoveryPolicy, type FirmwareUpdateCheckpoint, type FirmwareUpdateCommand } from './firmware-update';
import type { firmwareWireTransport } from './firmware-wire';

export type FirmwareInstallRecord = Readonly<{
  schemaVersion: 1; packageSHA256: string; checkpoint: FirmwareUpdateCheckpoint;
  stage: 'recovery-requested' | 'transfer' | 'awaiting-boot' | 'complete' | 'aborted';
}>;
export type FirmwareInstallProgress = Readonly<{ phase: string; committedBytes: number; totalBytes: number }>;
type Port = ReturnType<typeof firmwareWireTransport>;
type Dependencies = {
  query: () => Promise<FirmwareDevice>; port: Port; policy: FirmwareRecoveryPolicy;
  recheckPublication: (device: FirmwareDevice) => Promise<unknown>;
  save: (record: FirmwareInstallRecord) => Promise<void>;
  active: () => boolean; now: () => number; progress: (progress: FirmwareInstallProgress) => void;
};

/** Stored metadata never substitutes for a freshly verified package or device query. */
export function parseFirmwareInstallRecord(text: string): FirmwareInstallRecord {
  if (text.length > 8192) throw new Error('Saved firmware update is too large.');
  const r = JSON.parse(text) as FirmwareInstallRecord, c = r?.checkpoint;
  if (r?.schemaVersion !== 1 || !firmwareDigest(r.packageSHA256) ||
    !['recovery-requested', 'transfer', 'awaiting-boot', 'complete', 'aborted'].includes(r.stage) ||
    c?.schemaVersion !== 1 || !firmwareIdentifier(c.transferId) || !firmwareIdentifier(c.packageId) ||
    typeof c.identity !== 'string' || c.identity.length > 1024 || !firmwareDigest(c.previousImageSHA256) ||
    !Number.isInteger(c.previousReleaseCounter) || c.previousReleaseCounter < 0 || c.previousReleaseCounter >= 0xffffffff ||
    !Number.isInteger(c.committedBytes) || c.committedBytes < 0 || c.committedBytes > 98304 ||
    !Number.isInteger(c.highestSubmittedBytes) || c.highestSubmittedBytes < c.committedBytes || c.highestSubmittedBytes > 98304 ||
    !Number.isInteger(c.nextRequestId) || c.nextRequestId < 1 || c.nextRequestId > 0xffffffff ||
    (c.nextRequestId === 1 && (c.committedBytes !== 0 || c.highestSubmittedBytes !== 0 || r.stage !== 'recovery-requested'))) {
    throw new Error('Saved firmware update is invalid.');
  }
  return r;
}

/** A foreground-only installation transaction. Each durable intent is saved before USB submission.
 * A reconnect is a separate user action. Lost replies are reconciled, never blindly retried.
 */
export class FirmwareInstaller {
  private session: FirmwareUpdateSession;
  private stage: FirmwareInstallRecord['stage'] = 'recovery-requested';
  private stopped = false;
  private working = false;
  private recoveryRequested = false;
  constructor(private readonly pkg: VerifiedFirmwarePackage, device: FirmwareDevice,
    private readonly packageSHA256: string, transferId: string, private readonly io: Dependencies,
    saved?: FirmwareInstallRecord) {
    if (!firmwareDigest(packageSHA256)) throw new Error('A verified package hash is required.');
    if (pkg.manifest.payloadLength !== 98304 || device.maximumChunkBytes < 256) throw new Error('This USB updater requires a 96 KiB slot image and 256-byte writes.');
    if (saved && saved.packageSHA256 !== packageSHA256) throw new Error('The saved update selects a different package.');
    this.session = saved ? FirmwareUpdateSession.restore(pkg, device, io.policy, saved.checkpoint)
      : new FirmwareUpdateSession(pkg, device, io.policy, transferId);
    if (saved) { this.stage = saved.stage; this.recoveryRequested = true; }
  }
  pause() { this.stopped = true; }
  private requireActive() {
    if (this.stopped || !this.io.active()) throw new Error('Update paused. Reconnect and check its saved progress to continue.');
  }
  private confirmation() {
    const c = this.session.checkpoint(), id = JSON.parse(c.identity) as string[];
    return { packageId: this.pkg.manifest.packageId, serial: id[0], payloadSHA256: this.pkg.manifest.payloadSHA256 };
  }
  private async save() {
    await this.io.save({ schemaVersion: 1, packageSHA256: this.packageSHA256, checkpoint: this.session.checkpoint(), stage: this.stage });
    this.io.progress({ phase: this.stage === 'recovery-requested' ? this.stage : this.session.phase, ...this.session.progress });
  }
  private async fresh() { this.requireActive(); const d = await this.io.query(); this.requireActive(); return d; }
  private async send(command: FirmwareUpdateCommand) {
    await this.save(); // This must finish successfully before any erase, program or activation request.
    this.requireActive();
    const receipt = await this.io.port.execute(command);
    this.session.acknowledge(receipt); // Preserve a received ACK even if the app paused meanwhile.
    await this.save();
  }
  private async exclusive<T>(action: () => Promise<T>): Promise<T> {
    if (this.working) throw new Error('Wait for the current firmware operation.');
    this.working = true;
    try { this.requireActive(); return await action(); }
    catch (error) { this.session.interrupted(); throw error; }
    finally { this.working = false; }
  }
  async start() {
    return this.exclusive(async () => {
      if (this.recoveryRequested) throw new Error('Recovery was already requested. Reconnect and continue the saved update.');
      let device = await this.fresh();
      await this.io.recheckPublication(device);
      device = await this.fresh(); // Network verification must not make USB preflight stale.
      this.session.prepareRecovery(device, this.confirmation(), this.io.now());
      this.stage = 'recovery-requested'; await this.save(); this.requireActive();
      this.recoveryRequested = true;
      await this.io.port.enterRecovery(1, this.session.transferId);
      return 'reconnect-recovery' as const;
    });
  }
  async continue() {
    return this.exclusive(async () => {
      let device = await this.fresh();
      if (this.session.phase === 'prepared') {
        // Never resend ENTER_RECOVERY after a lost ACK, even when the old app still answers.
        this.session.checkRecovery(device, this.io.now());
        await this.io.recheckPublication(device); device = await this.fresh();
        const begin = this.session.beginInRecovery(device, this.confirmation(), this.io.now());
        this.stage = 'transfer'; await this.send(begin);
      } else {
        if (!['interrupted', 'awaiting-boot'].includes(this.session.phase)) this.session.interrupted();
        const status = await this.io.port.status(0xfffffffe, this.session.transferId);
        device = await this.fresh();
        await this.session.resume(device, status, this.confirmation(), this.io.now());
        await this.save();
      }
      if (this.session.phase === 'complete' || this.session.phase === 'aborted') {
        this.stage = this.session.phase; await this.save(); return this.stage;
      }
      if (this.session.phase === 'awaiting-boot') return 'reconnect-trial' as const;
      if (this.session.phase === 'trial') {
        await this.io.recheckPublication(device); device = await this.fresh();
        await this.send(this.session.confirmBoot(device, this.io.now()));
        this.stage = 'complete'; await this.save(); return 'complete' as const;
      }
      // A resumed staged image must still be a published release before programming continues.
      await this.io.recheckPublication(device); device = await this.fresh();
      this.session.checkRecovery(device, this.io.now());
      while (this.session.phase === 'transferring' && this.session.progress.committedBytes < this.session.progress.totalBytes) {
        this.requireActive(); await this.send(this.session.nextChunk());
      }
      if (this.session.phase === 'transferring') await this.send(this.session.verify());
      if (this.session.phase !== 'verified') throw new Error('The device has not verified the staged image.');
      await this.io.recheckPublication(await this.fresh());
      this.session.checkRecovery(await this.fresh(), this.io.now());
      this.stage = 'awaiting-boot'; await this.send(this.session.activate());
      return 'reconnect-trial' as const;
    });
  }
  async abort() {
    return this.exclusive(async () => {
      this.session.interrupted();
      const status = await this.io.port.status(0xfffffffe, this.session.transferId);
      const device = await this.fresh();
      await this.session.resume(device, status, this.confirmation(), this.io.now());
      this.session.checkRecovery(device, this.io.now());
      await this.send(this.session.abort());
      this.stage = 'aborted'; await this.save();
    });
  }
}
