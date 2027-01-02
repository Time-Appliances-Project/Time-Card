import { compareFirmwareAppVersions, firmwareAuthentication, firmwareChunk, firmwareCounter, firmwareDigest, firmwareIdentifier, firmwarePrefixHash,
  type VerifiedFirmwarePackage } from './package';

/** Persistent-update contract. Hardware admission remains independently gated. */
export type FirmwareDevice = Readonly<{
  serial: string; mac: string; model: string; chip: string; hardwareRevision: string; imageABI: string;
  imageVersion: string; imageSHA256: string; releaseCounter: number;
  confirmedImageSHA256: string; confirmedReleaseCounter: number; bootState: 'confirmed' | 'trial' | 'rescue';
  updaterABI: number; bootloaderABI: number; recoveryProtocol: string; recoveryImageSHA256: string; recoveryIdentityScope: 'factory-only-v1' | 'resident-chain-v1';
  /** Host-derived admission for a non-durable resident hold; grants no flash capability. */
  recoveryBootHold?: boolean;
  recoveryEntry: boolean; trialConfirmation: boolean; inactiveSlotStaging: boolean; atomicActivation: boolean; protectedRecovery: boolean; trialBootRollback: boolean;
  rollbackTrigger: 'next-boot' | 'watchdog'; maximumImageBytes: number; maximumChunkBytes: number; maximumManifestBytes: number;
  timingIdle: boolean; cleanupConfirmed: boolean; observedAtMilliseconds: number;
}>;
export type FirmwareRecoveryPolicy = Readonly<{ qualifiedRecoveryImages: ReadonlySet<string>; appVersion: string; channel: 'stable' | 'beta' }>;
export type FirmwareConfirmation = Readonly<{ packageId: string; serial: string; payloadSHA256: string }>;
export type FirmwareUpdatePhase = 'prepared' | 'transferring' | 'verifying' | 'verified' | 'activating' |
  'awaiting-boot' | 'trial' | 'confirming' | 'complete' | 'aborting' | 'aborted' | 'interrupted' | 'reconciling';
type Operation = 'begin' | 'write' | 'verify' | 'activate' | 'confirm' | 'abort';
export type FirmwareUpdateCommand = Readonly<{
  operation: Operation; transferId: string; requestId: number; packageId: string;
  serial: string; mac: string; payloadSHA256: string; releaseCounter: number;
  offset?: number; data?: Uint8Array;
  manifestBytes?: Uint8Array; signature?: Uint8Array;
}>;
export type FirmwareUpdateReceipt = Readonly<{
  operation: Operation; transferId: string; requestId: number; serial: string; mac: string;
  payloadSHA256: string; releaseCounter: number; committedBytes: number;
  phase: 'receiving' | 'verified' | 'rebooting' | 'confirmed' | 'aborted';
  confirmedImageSHA256: string; confirmedReleaseCounter: number;
}>;
export type FirmwareResumeStatus = Readonly<{
  transferId: string; packageId: string; payloadSHA256: string; releaseCounter: number;
  phase: 'receiving' | 'verified' | 'rebooting' | 'trial' | 'confirmed' | 'aborted';
  committedBytes: number; prefixSHA256: string; lastRequestId: number;
}>;
export type FirmwareUpdateCheckpoint = Readonly<{
  schemaVersion: 1; transferId: string; packageId: string; identity: string;
  previousImageSHA256: string; previousReleaseCounter: number;
  committedBytes: number; highestSubmittedBytes: number; nextRequestId: number;
}>;
const stagingCapabilities = (d: FirmwareDevice) => d.inactiveSlotStaging === true && d.atomicActivation === true &&
  d.protectedRecovery === true && d.trialBootRollback === true;
const confirmationCapabilities = (d: FirmwareDevice) => d.trialConfirmation === true &&
  d.inactiveSlotStaging === false && d.atomicActivation === false && d.protectedRecovery === false &&
  d.trialBootRollback === false && ['trial', 'confirmed'].includes(d.bootState);
const identity = (d: FirmwareDevice) => JSON.stringify([d.serial, d.mac, d.model, d.chip, d.hardwareRevision, d.recoveryImageSHA256, d.recoveryIdentityScope]);
const validBytes = (value: number, maximum: number) => Number.isInteger(value) && value >= 0 && value <= maximum;

/** Pure coordinator: callers execute returned commands through a separately qualified transport. */
export class FirmwareUpdateSession {
  private phaseValue: FirmwareUpdatePhase = 'prepared';
  private committed = 0;
  private highestSubmitted = 0;
  private nextRequest = 1;
  private pending: { command: FirmwareUpdateCommand; expectedBytes: number } | null = null;
  private lastReceipt: string | null = null;
  private reconciliation = 0;
  private readonly deviceIdentity: string;
  private readonly serial: string;
  private readonly mac: string;
  private readonly chunkBytes: number;
  private previousImage: string;
  private previousCounter: number;
  private readonly qualifiedRecoveryImages: ReadonlySet<string>;

  constructor(readonly pkg: VerifiedFirmwarePackage, device: FirmwareDevice,
    policy: FirmwareRecoveryPolicy, readonly transferId: string) {
    firmwareChunk(pkg, 0, 0); // Reject a forged structural cast of an unverified package.
    if (compareFirmwareAppVersions(policy.appVersion, pkg.manifest.minimumAppVersion) < 0 ||
      !['stable', 'beta'].includes(policy.channel) || (policy.channel === 'stable' && pkg.manifest.channel !== 'stable')) {
      throw new Error('The app version or selected release channel does not permit this package.');
    }
    if (!firmwareIdentifier(transferId)) throw new Error('A unique update transfer identifier is required.');
    this.qualifiedRecoveryImages = new Set(policy.qualifiedRecoveryImages);
    this.checkDevice(device);
    this.deviceIdentity = identity(device); this.serial = device.serial; this.mac = device.mac;
    this.previousImage = device.confirmedImageSHA256; this.previousCounter = device.confirmedReleaseCounter;
    this.chunkBytes = Math.min(device.maximumChunkBytes, 256);
  }
  get phase() { return this.phaseValue; }
  get progress() { return { committedBytes: this.committed, totalBytes: this.pkg.manifest.payloadLength }; }
  get canAbort() { return !this.pending && (this.phaseValue === 'transferring' || this.phaseValue === 'verified'); }

  private checkDevice(d: FirmwareDevice) {
    const m = this.pkg.manifest;
    if (!/^[A-Za-z0-9._-]{1,64}$/.test(d.serial) || !/^[0-9a-f]{2}(?::[0-9a-f]{2}){5}$/.test(d.mac) ||
      d.model !== m.model || d.chip !== m.chip || d.hardwareRevision !== m.hardwareRevision || d.imageABI !== m.imageABI ||
      !firmwareCounter(d.updaterABI) || d.updaterABI < m.minimumUpdaterABI || !firmwareCounter(d.bootloaderABI) || d.bootloaderABI < m.minimumBootloaderABI ||
      d.recoveryIdentityScope !== 'resident-chain-v1' || d.recoveryProtocol !== m.recoveryProtocol || (!stagingCapabilities(d) && !confirmationCapabilities(d)) ||
      !['confirmed', 'trial', 'rescue'].includes(d.bootState) ||
      !['next-boot', 'watchdog'].includes(d.rollbackTrigger) || !firmwareDigest(d.recoveryImageSHA256) || !this.qualifiedRecoveryImages.has(d.recoveryImageSHA256) ||
      !Number.isInteger(d.maximumImageBytes) || d.maximumImageBytes < m.payloadLength || !Number.isInteger(d.maximumChunkBytes) || d.maximumChunkBytes < 1 ||
      !Number.isInteger(d.maximumManifestBytes) || d.maximumManifestBytes < firmwareAuthentication(this.pkg).manifestBytes.length ||
      !firmwareDigest(d.imageSHA256) || !firmwareDigest(d.confirmedImageSHA256) || !firmwareCounter(d.releaseCounter) || !firmwareCounter(d.confirmedReleaseCounter)) {
      throw new Error('This device does not have a compatible, qualified recovery updater.');
    }
  }
  private freshDevice(d: FirmwareDevice, now: number) {
    this.checkDevice(d);
    if (identity(d) !== this.deviceIdentity || !Number.isFinite(now) || !Number.isFinite(d.observedAtMilliseconds) ||
      now - d.observedAtMilliseconds < 0 || now - d.observedAtMilliseconds >= 2000 || d.timingIdle !== true || d.cleanupConfirmed !== true) {
      throw new Error('Reconnect the same device and confirm that timing has stopped.');
    }
  }
  private confirm(c: FirmwareConfirmation) {
    if (c.packageId !== this.pkg.manifest.packageId || c.serial !== this.serial || c.payloadSHA256 !== this.pkg.manifest.payloadSHA256) {
      throw new Error('Explicit confirmation must match this package and device.');
    }
  }
  private request(operation: Operation, expectedBytes = this.committed, data?: Uint8Array): FirmwareUpdateCommand {
    if (this.pending || this.nextRequest > 0xffffffff) throw new Error('Resolve the pending update request before continuing.');
    const m = this.pkg.manifest;
    const command = Object.freeze({ operation, transferId: this.transferId, requestId: this.nextRequest++,
      packageId: m.packageId, serial: this.serial, mac: this.mac, payloadSHA256: m.payloadSHA256, releaseCounter: m.releaseCounter,
      ...(data ? { offset: this.committed, data } : {}), ...(operation === 'begin' ? firmwareAuthentication(this.pkg) : {}) });
    this.pending = { command, expectedBytes };
    return command;
  }
  prepareRecovery(device: FirmwareDevice, confirmation: FirmwareConfirmation, now: number) {
    if (this.phaseValue !== 'prepared') throw new Error('This update has already begun.');
    this.freshDevice(device, now); this.confirm(confirmation);
    if (device.recoveryEntry !== true) throw new Error('This firmware cannot enter the qualified recovery updater.');
    if (device.bootState !== 'confirmed' || device.imageSHA256 !== this.previousImage || device.confirmedImageSHA256 !== this.previousImage ||
      device.releaseCounter !== this.previousCounter || device.confirmedReleaseCounter !== this.previousCounter || this.pkg.manifest.releaseCounter <= this.previousCounter) {
      throw new Error('Updates require a confirmed current image and a newer signed release counter.');
    }
  }
  begin(device: FirmwareDevice, confirmation: FirmwareConfirmation, now: number) {
    this.requireStaging(device);
    this.prepareRecovery(device, confirmation, now);
    const command = this.request('begin', 0); this.phaseValue = 'transferring'; return command;
  }
  private requireStaging(device: FirmwareDevice) {
    if (!stagingCapabilities(device)) throw new Error('This firmware only confirms trial boots; reconnect the qualified recovery updater to install firmware.');
  }
  /** The USB updater stages only in resident recovery, after a separate acknowledged reboot. */
  checkRecovery(device: FirmwareDevice, now: number) {
    this.freshDevice(device, now); this.requireStaging(device);
    if (device.bootState !== 'rescue' || device.imageSHA256 !== device.recoveryImageSHA256 ||
      device.confirmedImageSHA256 !== this.previousImage || device.confirmedReleaseCounter !== this.previousCounter ||
      this.pkg.manifest.releaseCounter <= this.previousCounter) throw new Error('Reconnect the same device in its qualified recovery mode.');
  }
  beginInRecovery(device: FirmwareDevice, confirmation: FirmwareConfirmation, now: number) {
    if (this.phaseValue !== 'prepared') throw new Error('This update has already begun.');
    this.checkRecovery(device, now); this.confirm(confirmation);
    const command = this.request('begin', 0); this.phaseValue = 'transferring'; return command;
  }
  nextChunk() {
    if (this.phaseValue !== 'transferring' || this.committed >= this.pkg.manifest.payloadLength) throw new Error('No firmware chunk is ready.');
    const end = Math.min(this.committed + this.chunkBytes, this.pkg.manifest.payloadLength);
    const command = this.request('write', end, firmwareChunk(this.pkg, this.committed, end - this.committed));
    this.highestSubmitted = Math.max(this.highestSubmitted, end); return command;
  }
  verify() {
    if (this.phaseValue !== 'transferring' || this.committed !== this.pkg.manifest.payloadLength) throw new Error('Transfer every byte before verification.');
    const command = this.request('verify'); this.phaseValue = 'verifying'; return command;
  }
  activate() {
    if (this.phaseValue !== 'verified') throw new Error('The device must verify the complete image before activation.');
    const command = this.request('activate'); this.phaseValue = 'activating'; return command;
  }
  confirmBoot(device: FirmwareDevice, now: number) {
    if (this.phaseValue !== 'trial') throw new Error('Verify the restarted trial image before confirming it.');
    this.freshDevice(device, now); this.requireTargetImage(device);
    if (device.trialConfirmation !== true || device.bootState !== 'trial' || device.confirmedImageSHA256 !== this.previousImage || device.confirmedReleaseCounter !== this.previousCounter) {
      throw new Error('The device is not running the expected trial image with its original recovery image.');
    }
    const command = this.request('confirm'); this.phaseValue = 'confirming'; return command;
  }
  abort() {
    if (!this.canAbort) throw new Error('An update can only be canceled at an acknowledged safe boundary.');
    const command = this.request('abort'); this.phaseValue = 'aborting'; return command;
  }
  acknowledge(r: FirmwareUpdateReceipt): boolean {
    const serialized = JSON.stringify([r.operation, r.transferId, r.requestId, r.serial, r.mac, r.payloadSHA256,
      r.releaseCounter, r.committedBytes, r.phase, r.confirmedImageSHA256, r.confirmedReleaseCounter]);
    if (serialized === this.lastReceipt) return false;
    const p = this.pending, m = this.pkg.manifest;
    if (!p || r.operation !== p.command.operation || r.requestId !== p.command.requestId || r.transferId !== this.transferId ||
      r.serial !== this.serial || r.mac !== this.mac || r.payloadSHA256 !== m.payloadSHA256 || r.releaseCounter !== m.releaseCounter ||
      r.committedBytes !== p.expectedBytes) throw new Error('Update acknowledgment does not match the pending request.');
    const phase = { begin: 'receiving', write: 'receiving', verify: 'verified', activate: 'rebooting', confirm: 'confirmed', abort: 'aborted' } as const;
    const confirming = r.operation === 'confirm';
    if (r.phase !== phase[r.operation] || r.confirmedImageSHA256 !== (confirming ? m.payloadSHA256 : this.previousImage) ||
      r.confirmedReleaseCounter !== (confirming ? m.releaseCounter : this.previousCounter)) throw new Error('The device has not confirmed the expected update state.');
    this.committed = r.committedBytes; this.pending = null; this.lastReceipt = serialized;
    this.phaseValue = ({ begin: 'transferring', write: 'transferring', verify: 'verified', activate: 'awaiting-boot',
      confirm: 'complete', abort: 'aborted' } as const)[r.operation];
    return true;
  }
  /** Never retry an ambiguous erase, write, activation or confirmation blindly. Query first. */
  interrupted() {
    if (['prepared', 'complete', 'aborted'].includes(this.phaseValue)) return;
    this.reconciliation++; this.pending = null; this.phaseValue = 'interrupted';
  }
  checkpoint(): FirmwareUpdateCheckpoint {
    return Object.freeze({ schemaVersion: 1, transferId: this.transferId, packageId: this.pkg.manifest.packageId,
      identity: this.deviceIdentity, previousImageSHA256: this.previousImage, previousReleaseCounter: this.previousCounter,
      committedBytes: this.committed, highestSubmittedBytes: this.highestSubmitted, nextRequestId: this.nextRequest });
  }
  static restore(pkg: VerifiedFirmwarePackage, device: FirmwareDevice, policy: FirmwareRecoveryPolicy, saved: FirmwareUpdateCheckpoint) {
    const session = new FirmwareUpdateSession(pkg, device, policy, saved.transferId), length = pkg.manifest.payloadLength;
    if (saved.schemaVersion !== 1 || saved.packageId !== pkg.manifest.packageId || saved.identity !== session.deviceIdentity ||
      !firmwareDigest(saved.previousImageSHA256) || !firmwareCounter(saved.previousReleaseCounter) ||
      saved.previousReleaseCounter >= pkg.manifest.releaseCounter ||
      !validBytes(saved.committedBytes, length) || !validBytes(saved.highestSubmittedBytes, length) || saved.committedBytes > saved.highestSubmittedBytes ||
      !Number.isInteger(saved.nextRequestId) || saved.nextRequestId < 1 || saved.nextRequestId > 0xffffffff ||
      (saved.nextRequestId === 1 && (saved.committedBytes !== 0 || saved.highestSubmittedBytes !== 0))) throw new Error('Invalid saved update checkpoint.');
    session.previousImage = saved.previousImageSHA256; session.previousCounter = saved.previousReleaseCounter;
    session.committed = saved.committedBytes; session.highestSubmitted = saved.highestSubmittedBytes; session.nextRequest = saved.nextRequestId;
    session.phaseValue = saved.nextRequestId === 1 ? 'prepared' : 'interrupted'; return session;
  }
  async resume(device: FirmwareDevice, status: FirmwareResumeStatus, confirmation: FirmwareConfirmation, now: number) {
    if (!['interrupted', 'awaiting-boot'].includes(this.phaseValue)) throw new Error('This update is not waiting for reconciliation.');
    this.freshDevice(device, now); this.confirm(confirmation);
    const m = this.pkg.manifest;
    if (status.transferId !== this.transferId || status.packageId !== m.packageId || status.payloadSHA256 !== m.payloadSHA256 ||
      status.releaseCounter !== m.releaseCounter || !validBytes(status.committedBytes, this.highestSubmitted) ||
      !firmwareDigest(status.prefixSHA256) || !firmwareCounter(status.lastRequestId) ||
      !['receiving', 'verified', 'rebooting', 'trial', 'confirmed', 'aborted'].includes(status.phase)) {
      throw new Error('The device update does not match this saved transfer.');
    }
    const token = ++this.reconciliation; this.phaseValue = 'reconciling';
    try {
      if (await firmwarePrefixHash(this.pkg, status.committedBytes) !== status.prefixSHA256) throw new Error('The staged firmware prefix does not match the signed package.');
      if (token !== this.reconciliation) throw new Error('Update reconciliation was interrupted.');
      if (status.phase !== 'receiving' && status.phase !== 'aborted' && status.committedBytes !== m.payloadLength) throw new Error('The device has not staged the complete image.');
      if (status.phase === 'trial' || status.phase === 'confirmed') this.requireTargetImage(device);
      if (status.phase === 'confirmed') {
        if (device.bootState !== 'confirmed' || device.confirmedImageSHA256 !== m.payloadSHA256 || device.confirmedReleaseCounter !== m.releaseCounter) throw new Error('The new image is not confirmed.');
      } else if (device.confirmedImageSHA256 !== this.previousImage || device.confirmedReleaseCounter !== this.previousCounter) throw new Error('The previous recovery image identity changed.');
      if (status.phase === 'trial' && device.bootState !== 'trial') throw new Error('Expected a trial boot.');
      if (['receiving', 'verified', 'rebooting', 'aborted'].includes(status.phase)) this.requireStaging(device);
      if (['receiving', 'verified', 'rebooting', 'aborted'].includes(status.phase) && !(
        (device.bootState === 'confirmed' && device.imageSHA256 === this.previousImage && device.releaseCounter === this.previousCounter) ||
        (device.bootState === 'rescue' && device.imageSHA256 === device.recoveryImageSHA256))) throw new Error('The device is not in the expected recovery state.');
      this.committed = status.committedBytes;
      this.nextRequest = Math.max(this.nextRequest, status.lastRequestId + 1);
      // Durable activation may precede a reset or application entry. Wait for the
      // trial image's identity instead of repeating ACTIVATE after a lost reply.
      this.phaseValue = ({ receiving: 'transferring', verified: 'verified', rebooting: 'awaiting-boot',
        trial: 'trial', confirmed: 'complete', aborted: 'aborted' } as const)[status.phase];
    } catch (error) { this.phaseValue = 'interrupted'; throw error; }
  }
  private requireTargetImage(device: FirmwareDevice) {
    const m = this.pkg.manifest;
    if (device.imageSHA256 !== m.payloadSHA256 || device.releaseCounter !== m.releaseCounter || device.imageVersion !== m.imageVersion) {
      throw new Error('The restarted device is not running the selected firmware image.');
    }
  }
}
