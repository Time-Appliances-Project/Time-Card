import { constants, createHash, generateKeyPairSync, sign, verify } from 'node:crypto';
import { canonicalFirmwareManifest, firmwareSignatureMessage, type FirmwareManifest, type FirmwareTrust } from '../../src/features/timestick/firmware-package';
import type { FirmwareDevice } from '../../src/features/timestick/firmware-update';

const keys = generateKeyPairSync('rsa', { modulusLength: 3072 });
export const publicModulusHex = Buffer.from(keys.publicKey.export({ format: 'jwk' }).n!, 'base64url').toString('hex');
export const hash = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
export const trust: FirmwareTrust = { keys: new Map([['test-release', {
  algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384,
  verify: async (message, signature) => verify('sha256', message, { key: keys.publicKey, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }, signature),
}]]), sha256: async bytes => new Uint8Array(createHash('sha256').update(bytes).digest()) };
export const packageId = '6407ec2e-1147-43b7-a451-96554b83f4f0';
export const transferId = '1bb97716-5f25-4e94-af60-7aa1168545b7';
export const recoveryHash = '22'.repeat(32), previousHash = '11'.repeat(32);
export const recoveryPolicy = { qualifiedRecoveryImages: new Set([recoveryHash]), appVersion: '1.1.1', channel: 'stable' as const };
export function signedContainer(manifestJSON: string, payload: Uint8Array) {
  const manifestBytes = new TextEncoder().encode(manifestJSON);
  const signature = new Uint8Array(sign('sha256', firmwareSignatureMessage(manifestBytes), {
    key: keys.privateKey, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32,
  }));
  const bytes = new Uint8Array(16 + manifestBytes.length + signature.length + payload.length);
  bytes.set(new TextEncoder().encode('TSTKFW01'));
  const header = new DataView(bytes.buffer); header.setUint32(8, manifestBytes.length, true); header.setUint16(12, signature.length, true);
  bytes.set(manifestBytes, 16); bytes.set(signature, 16 + manifestBytes.length); bytes.set(payload, 16 + manifestBytes.length + signature.length);
  return { bytes, signature, manifestJSON };
}
export function fixture(overrides: Partial<FirmwareManifest> = {}, payload = Uint8Array.from({ length: 600 }, (_, i) => i & 255)) {
  const manifest: FirmwareManifest = { schemaVersion: 1, packageId, keyId: 'test-release', signatureAlgorithm: 'rsa-pss-sha256-3072',
    model: 'TimeStick3', chip: 'AX88279A', hardwareRevision: 'test-revision', imageABI: 'tstk-dedicated-v1',
    minimumUpdaterABI: 1, minimumBootloaderABI: 1, imageVersion: '2.0.0', releaseCounter: 2,
    payloadLength: payload.length, payloadSHA256: hash(payload), payloadKind: 'inactive-slot-image', recoveryProtocol: 'tstk-ab-v1',
    channel: 'stable', minimumAppVersion: '1.1.1', releaseNotes: 'Test fixture only.\nContains no device firmware.', ...overrides };
  return { ...signedContainer(canonicalFirmwareManifest(manifest), payload), manifest, payload };
}
export function device(overrides: Partial<FirmwareDevice> = {}): FirmwareDevice {
  return { serial: 'TEST0001', mac: '02:00:00:00:00:01', model: 'TimeStick3', chip: 'AX88279A', hardwareRevision: 'test-revision', imageABI: 'tstk-dedicated-v1',
    imageVersion: '1.0.0', imageSHA256: previousHash, releaseCounter: 1, confirmedImageSHA256: previousHash, confirmedReleaseCounter: 1, bootState: 'confirmed',
    updaterABI: 1, bootloaderABI: 1, recoveryProtocol: 'tstk-ab-v1', recoveryImageSHA256: recoveryHash, recoveryIdentityScope: 'resident-chain-v1',
    recoveryEntry: true, trialConfirmation: true, inactiveSlotStaging: true, atomicActivation: true, protectedRecovery: true, trialBootRollback: true, rollbackTrigger: 'next-boot',
    maximumImageBytes: 4 * 1024 * 1024, maximumChunkBytes: 256, maximumManifestBytes: 16 * 1024,
    timingIdle: true, cleanupConfirmed: true, observedAtMilliseconds: 1000, ...overrides };
}
