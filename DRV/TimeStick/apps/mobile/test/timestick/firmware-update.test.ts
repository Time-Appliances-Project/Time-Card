import { describe, expect, it } from 'vitest';
import { validateFirmwarePackage } from '../../src/features/timestick/firmware-package';
import { FirmwareUpdateSession, type FirmwareUpdateCommand, type FirmwareUpdateReceipt } from '../../src/features/timestick/firmware-update';
import { device, fixture, hash, previousHash, recoveryPolicy, transferId, trust } from './firmware-fixture';

async function prepared(overrides = {}) {
  const f = fixture(overrides), pkg = await validateFirmwarePackage(f.bytes, trust);
  const session = new FirmwareUpdateSession(pkg, device(), recoveryPolicy, transferId);
  const confirmation = { packageId: f.manifest.packageId, serial: device().serial, payloadSHA256: f.manifest.payloadSHA256 };
  const receipt = (command: FirmwareUpdateCommand, changes: Partial<FirmwareUpdateReceipt> = {}): FirmwareUpdateReceipt => ({
    operation: command.operation, transferId, requestId: command.requestId, serial: device().serial, mac: device().mac,
    payloadSHA256: f.manifest.payloadSHA256, releaseCounter: f.manifest.releaseCounter,
    committedBytes: command.operation === 'write' ? command.offset! + command.data!.length : session.progress.committedBytes,
    phase: ({ begin: 'receiving', write: 'receiving', verify: 'verified', activate: 'rebooting', confirm: 'confirmed', abort: 'aborted' } as const)[command.operation],
    confirmedImageSHA256: command.operation === 'confirm' ? f.manifest.payloadSHA256 : previousHash,
    confirmedReleaseCounter: command.operation === 'confirm' ? f.manifest.releaseCounter : 1, ...changes });
  const upload = () => {
    session.acknowledge(receipt(session.begin(device(), confirmation, 1000)));
    while (session.progress.committedBytes < f.payload.length) session.acknowledge(receipt(session.nextChunk()));
  };
  const status = (phase: 'receiving' | 'verified' | 'rebooting' | 'trial' | 'confirmed' | 'aborted', count: number, lastRequestId = 8) => ({
    transferId, packageId: f.manifest.packageId, payloadSHA256: f.manifest.payloadSHA256, releaseCounter: f.manifest.releaseCounter,
    phase, committedBytes: count, prefixSHA256: hash(f.payload.slice(0, count)), lastRequestId });
  const trial = () => device({ imageVersion: f.manifest.imageVersion, imageSHA256: f.manifest.payloadSHA256, releaseCounter: f.manifest.releaseCounter, bootState: 'trial', recoveryEntry: false, trialConfirmation: true, inactiveSlotStaging: false, atomicActivation: false, protectedRecovery: false, trialBootRollback: false });
  return { f, pkg, session, confirmation, receipt, upload, status, trial };
}
describe('firmware update transaction model', () => {
  it('refuses current timing-only firmware and unqualified recovery claims', async () => {
    const { pkg } = await prepared();
    for (const change of [{ recoveryIdentityScope: 'factory-only-v1' as const }, { protectedRecovery: false }, { trialBootRollback: false }, { atomicActivation: false },
      { inactiveSlotStaging: false }, { updaterABI: 0 }, { maximumImageBytes: 100 }, { hardwareRevision: 'other' }]) {
      expect(() => new FirmwareUpdateSession(pkg, device(change), recoveryPolicy, transferId)).toThrow(/qualified/);
    }
    expect(() => new FirmwareUpdateSession(pkg, device(), { ...recoveryPolicy, qualifiedRecoveryImages: new Set() }, transferId)).toThrow(/qualified/);
    expect(() => new FirmwareUpdateSession(pkg, device(), { ...recoveryPolicy, appVersion: '1.0.0' }, transferId)).toThrow(/app version/);
    expect(() => new FirmwareUpdateSession(pkg, device({ protectedRecovery: 'false' as unknown as boolean }), recoveryPolicy, transferId)).toThrow(/qualified/);
    expect(() => new FirmwareUpdateSession(pkg, device({ bootState: 'unknown' as 'rescue' }), recoveryPolicy, transferId)).toThrow(/qualified/);
  });
  it('requires explicit exact confirmation, fresh idle status and an increasing release counter', async () => {
    const { session, confirmation } = await prepared();
    expect(() => session.begin(device(), { ...confirmation, serial: 'OTHER' }, 1000)).toThrow(/confirmation/);
    expect(() => session.begin(device({ timingIdle: false }), confirmation, 1000)).toThrow(/stopped/);
    expect(() => session.begin(device({ cleanupConfirmed: 'false' as unknown as boolean }), confirmation, 1000)).toThrow(/stopped/);
    expect(() => session.begin(device(), confirmation, 3000)).toThrow(/Reconnect/);
    expect(() => session.begin(device({ serial: 'OTHER' }), confirmation, 1000)).toThrow(/same device/);
    const older = await prepared({ releaseCounter: 1 });
    expect(() => older.session.begin(device(), older.confirmation, 1000)).toThrow(/newer/);
  });
  it('advances only exact ordered acknowledgments and permits safe cancellation only between requests', async () => {
    const { session, confirmation, receipt } = await prepared();
    const begin = session.begin(device(), confirmation, 1000);
    expect(begin.manifestBytes?.length).toBeGreaterThan(0); expect(begin.signature?.length).toBe(384);
    expect(() => session.nextChunk()).toThrow(/pending/); expect(() => session.abort()).toThrow(/boundary/);
    session.acknowledge(receipt(begin));
    const first = session.nextChunk();
    for (const change of [{ requestId: 999 }, { committedBytes: 300 }, { serial: 'OTHER' }, { operation: 'verify' as const }, { payloadSHA256: '00'.repeat(32) }]) {
      expect(() => session.acknowledge(receipt(first, change))).toThrow(/match/);
      expect(session.progress.committedBytes).toBe(0);
    }
    const good = receipt(first); expect(session.acknowledge(good)).toBe(true);
    expect(session.acknowledge({ ...good })).toBe(false); expect(session.progress.committedBytes).toBe(256);
    expect(() => session.activate()).toThrow(/verify/);
    session.acknowledge(receipt(session.abort())); expect(session.phase).toBe('aborted');
  });
  it('reconciles a lost write acknowledgment with a verified staged prefix', async () => {
    const { session, confirmation, receipt, status } = await prepared();
    session.acknowledge(receipt(session.begin(device(), confirmation, 1000)));
    const lost = session.nextChunk(); session.interrupted();
    expect(() => session.acknowledge(receipt(lost))).toThrow(/match/);
    expect(() => session.nextChunk()).toThrow(/ready/);
    await expect(session.resume(device(), { ...status('receiving', 256), prefixSHA256: '00'.repeat(32) }, confirmation, 1000)).rejects.toThrow(/prefix/);
    expect(session.phase).toBe('interrupted');
    await session.resume(device(), status('receiving', 256, 40), confirmation, 1000);
    const next = session.nextChunk(); expect(next.offset).toBe(256); expect(next.requestId).toBe(41);
  });
  it('cannot stage or activate through a confirmation-only application bridge', async () => {
    const { pkg, confirmation, trial } = await prepared();
    const target = trial();
    const session = new FirmwareUpdateSession(pkg, target, recoveryPolicy, transferId);
    expect(() => session.begin(target, confirmation, 1000)).toThrow(/only confirms/);
    expect(() => session.checkRecovery(target, 1000)).toThrow(/only confirms/);
    expect(() => new FirmwareUpdateSession(pkg, { ...target, bootState: 'rescue' }, recoveryPolicy, transferId)).toThrow(/qualified/);
    expect(() => new FirmwareUpdateSession(pkg, { ...target, trialConfirmation: false }, recoveryPolicy, transferId)).toThrow(/qualified/);
  });
  it('allows a confirmed application to enter recovery without granting staging', async () => {
    const { pkg, confirmation } = await prepared();
    const target = device({ recoveryEntry: true, inactiveSlotStaging: false, atomicActivation: false,
      protectedRecovery: false, trialBootRollback: false });
    const session = new FirmwareUpdateSession(pkg, target, recoveryPolicy, transferId);
    expect(() => session.prepareRecovery(target, confirmation, 1000)).not.toThrow();
    expect(() => session.begin(target, confirmation, 1000)).toThrow(/only confirms/);
    expect(() => session.prepareRecovery({ ...target, recoveryEntry: false }, confirmation, 1000)).toThrow(/cannot enter/);
    expect(() => session.prepareRecovery({ ...target, bootState: 'trial' }, confirmation, 1000)).toThrow(/confirmed current/);
  });
  it('requires an explicit trial confirmation capability even when staging is supported', async () => {
    const { session, upload, receipt, status, trial, confirmation } = await prepared();
    upload(); session.acknowledge(receipt(session.verify())); session.acknowledge(receipt(session.activate()));
    await session.resume(trial(), status('trial', 600), confirmation, 1000);
    const withoutConfirmation = device({ ...trial(), trialConfirmation: false, inactiveSlotStaging: true,
      atomicActivation: true, protectedRecovery: true, trialBootRollback: true });
    expect(() => session.confirmBoot(withoutConfirmation, 1000)).toThrow(/original recovery/);
    expect(session.phase).toBe('trial');
  });
  it('requires the same physical identity and exact running image before confirming a trial', async () => {
    const { session, upload, receipt, status, trial, confirmation } = await prepared();
    upload(); session.acknowledge(receipt(session.verify())); session.acknowledge(receipt(session.activate()));
    expect(session.phase).toBe('awaiting-boot'); expect(() => session.abort()).toThrow(/boundary/);
    await expect(session.resume(trial(), { ...status('trial', 600), transferId: 'wrong' }, confirmation, 1000)).rejects.toThrow(/saved transfer/);
    await expect(session.resume(device({ ...trial(), serial: 'OTHER' }), status('trial', 600), confirmation, 1000)).rejects.toThrow(/same device/);
    await session.resume(trial(), status('trial', 600), confirmation, 1000);
    expect(() => session.confirmBoot(device(), 1000)).toThrow(/selected firmware/);
    expect(() => session.confirmBoot(device({ ...trial(), confirmedImageSHA256: 'ff'.repeat(32) }), 1000)).toThrow(/original recovery/);
    session.acknowledge(receipt(session.confirmBoot(trial(), 1000))); expect(session.phase).toBe('complete');
  });
  it('restores an interrupted process and recognizes an already confirmed target without repeating activation', async () => {
    const { session, pkg, upload, receipt, status, trial, confirmation, f } = await prepared();
    upload(); session.acknowledge(receipt(session.verify())); session.acknowledge(receipt(session.activate()));
    await session.resume(trial(), status('trial', 600), confirmation, 1000);
    session.confirmBoot(trial(), 1000); // Device confirmed, but the reply did not reach the app.
    const saved = session.checkpoint(), confirmed = device({ ...trial(), bootState: 'confirmed', confirmedImageSHA256: f.manifest.payloadSHA256, confirmedReleaseCounter: 2 });
    const restored = FirmwareUpdateSession.restore(pkg, confirmed, recoveryPolicy, saved);
    expect(restored.phase).toBe('interrupted');
    await restored.resume(confirmed, status('confirmed', 600), confirmation, 1000);
    expect(restored.phase).toBe('complete');
    expect(() => FirmwareUpdateSession.restore(pkg, confirmed, recoveryPolicy, { ...saved, highestSubmittedBytes: 9999 })).toThrow(/checkpoint/);
  });
  it('waits for the trial boot when activation is durable but its acknowledgment or reset was interrupted', async () => {
    const { session, pkg, upload, receipt, status, trial, confirmation } = await prepared();
    upload(); session.acknowledge(receipt(session.verify()));
    const activate = session.activate(); // PENDING reached flash, but the app never received the reply.
    const saved = session.checkpoint(); session.interrupted();
    await session.resume(device(), status('rebooting', 600, activate.requestId), confirmation, 1000);
    expect(session.phase).toBe('awaiting-boot');
    expect(() => session.activate()).toThrow(/verify/);
    expect(() => session.nextChunk()).toThrow(/ready/);
    expect(() => session.abort()).toThrow(/boundary/);
    expect(() => session.confirmBoot(device(), 1000)).toThrow(/trial image/);
    expect(() => session.acknowledge(receipt(activate))).toThrow(/pending request/);

    const rescue = device({ bootState: 'rescue', imageSHA256: device().recoveryImageSHA256 });
    const restored = FirmwareUpdateSession.restore(pkg, rescue, recoveryPolicy, saved);
    await restored.resume(rescue, status('rebooting', 600, activate.requestId), confirmation, 1000);
    expect(restored.phase).toBe('awaiting-boot');
    // Repeated STATUS while still in rescue does not emit or allow a second activation.
    await restored.resume(rescue, status('rebooting', 600, activate.requestId), confirmation, 1000);
    expect(() => restored.activate()).toThrow(/verify/);
    await restored.resume(trial(), status('trial', 600, activate.requestId), confirmation, 1000);
    const confirm = restored.confirmBoot(trial(), 1000);
    expect(confirm.operation).toBe('confirm'); expect(confirm.requestId).toBeGreaterThan(activate.requestId);
  });
  it('rejects rebooting status without a complete verified prefix and the unchanged confirmed recovery identity', async () => {
    const { session, upload, receipt, status, trial, confirmation } = await prepared();
    upload(); session.acknowledge(receipt(session.verify())); session.activate(); session.interrupted();
    await expect(session.resume(device(), status('rebooting', 256), confirmation, 1000)).rejects.toThrow(/complete image/);
    await expect(session.resume(device(), { ...status('rebooting', 600), prefixSHA256: '00'.repeat(32) }, confirmation, 1000)).rejects.toThrow(/prefix/);
    await expect(session.resume(device({ confirmedImageSHA256: 'ff'.repeat(32) }), status('rebooting', 600), confirmation, 1000)).rejects.toThrow(/identity changed/);
    await expect(session.resume(device({ confirmedReleaseCounter: 0 }), status('rebooting', 600), confirmation, 1000)).rejects.toThrow(/identity changed/);
    await expect(session.resume(trial(), status('rebooting', 600), confirmation, 1000)).rejects.toThrow(/only confirms/);
    expect(session.phase).toBe('interrupted');
  });
  it('treats a rolled-back trial as an aborted transfer instead of reactivating the failed image', async () => {
    const { session, pkg, upload, receipt, status, confirmation } = await prepared();
    upload(); session.acknowledge(receipt(session.verify())); session.acknowledge(receipt(session.activate()));
    const saved = session.checkpoint();
    const rescue = device({ bootState: 'rescue', imageSHA256: device().recoveryImageSHA256 });
    const restored = FirmwareUpdateSession.restore(pkg, rescue, recoveryPolicy, saved);
    await restored.resume(rescue, status('aborted', 600), confirmation, 1000);
    expect(restored.phase).toBe('aborted');
    expect(() => restored.activate()).toThrow(/verify/);
    expect(() => restored.begin(device(), confirmation, 1000)).toThrow(/already begun/);
    expect(() => restored.confirmBoot(device(), 1000)).toThrow(/trial image/);
  });
});
