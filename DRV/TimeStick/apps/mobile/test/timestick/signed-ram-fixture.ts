import { constants, createHash, generateKeyPairSync, sign, verify } from 'node:crypto';
import { canonicalRAMManifest, ramFirmwareTrust, ramSignatureMessage, type RAMManifest } from '../../../../packages/timestick-firmware/ram-package';

// Ephemeral test keys only. No release key is admitted by these fixtures.
const keys = generateKeyPairSync('rsa', { modulusLength: 3072 });
export const ramHash = (bytes: Uint8Array) => new Uint8Array(createHash('sha256').update(bytes).digest());
export const ramTestTrust = ramFirmwareTrust(async bytes => ramHash(bytes), new Map([['test-ram', {
  algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384,
  verify: async (message, signature) => verify('sha256', message, { key: keys.publicKey, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }, signature),
}]]));
export const ramOwner = '021bd365-bdec-4431-a811-ec12f3829c8d';
export function ramContainer(text: string, payload: Uint8Array, domainMessage: (bytes: Uint8Array) => Uint8Array = ramSignatureMessage) {
  const encoded = new TextEncoder().encode(text), signature = new Uint8Array(sign('sha256', domainMessage(encoded), { key: keys.privateKey, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }));
  const bytes = new Uint8Array(16 + encoded.length + signature.length + payload.length);
  bytes.set(new TextEncoder().encode('TSTKRM01')); const v = new DataView(bytes.buffer);
  v.setUint32(8, encoded.length, true); v.setUint16(12, signature.length, true);
  bytes.set(encoded, 16); bytes.set(signature, 16 + encoded.length); bytes.set(payload, 16 + encoded.length + signature.length);
  return bytes;
}
export function signedRAMFixture(overrides: Partial<RAMManifest> = {}) {
  const payload = Uint8Array.from({ length: 140 }, (_, i) => i & 255);
  const manifest: RAMManifest = { bssLength: 16, channel: 'beta', chip: 'AX88279A', codeLength: 132, dataLength: 8,
    hardwareRevision: 'test-v3', imageABI: 'tstk-tvr1-rv32-v1', imageVersion: 'test.1', keyId: 'test-ram', minimumAppVersion: '1.1.1',
    minimumBootloaderABI: 1, minimumRAMLoaderABI: 2, model: 'TimeStick3', packageId: 'c4f667c7-5e62-4a66-b098-a6ea4f4cdc9f',
    payloadKind: 'volatile-code-data', payloadLength: payload.length, payloadSHA256: Buffer.from(ramHash(payload)).toString('hex'),
    releaseCounter: 1, releaseNotes: 'Test fixture only.\nNo device firmware.', schemaVersion: 1,
    signatureAlgorithm: 'rsa-pss-sha256-3072', versionBytes: Buffer.from(payload.slice(132, 136)).toString('hex'), ...overrides };
  return { manifest, payload, bytes: ramContainer(canonicalRAMManifest(manifest), payload) };
}
