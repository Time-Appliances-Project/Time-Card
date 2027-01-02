/** Package contract only. No update transport or firmware image is bundled with ISPCS. */
export const MAX_FIRMWARE_BYTES = 4 * 1024 * 1024;
export const MAX_FIRMWARE_MANIFEST_BYTES = 16 * 1024;
const magic = new TextEncoder().encode('TSTKFW01');
const signingDomain = 'TimeStick firmware package v1\n';

export type FirmwareManifest = Readonly<{
  schemaVersion: 1; packageId: string; keyId: string; signatureAlgorithm: string;
  model: 'TimeStick3'; chip: 'AX88279A'; hardwareRevision: string; imageABI: string;
  minimumUpdaterABI: number; minimumBootloaderABI: number; imageVersion: string;
  releaseCounter: number; payloadLength: number; payloadSHA256: string;
  payloadKind: 'inactive-slot-image'; recoveryProtocol: 'tstk-ab-v1';
  channel: 'stable' | 'beta'; minimumAppVersion: string; releaseNotes: string;
}>;
export type TrustedFirmwareKey = Readonly<{
  algorithm: string; signatureBytes: number;
  verify: (message: Uint8Array, signature: Uint8Array) => Promise<boolean>;
}>;
export type FirmwareTrust = Readonly<{
  keys: ReadonlyMap<string, TrustedFirmwareKey>;
  sha256: (bytes: Uint8Array) => Promise<Uint8Array>;
}>;
export type VerifiedFirmwarePackage = Readonly<{ manifest: FirmwareManifest; fileBytes: number }>;
const verified = new WeakMap<VerifiedFirmwarePackage, {
  payload: Uint8Array; manifestBytes: Uint8Array; signature: Uint8Array; hash: FirmwareTrust['sha256'];
}>();
const fields = ['schemaVersion', 'packageId', 'keyId', 'signatureAlgorithm', 'model', 'chip', 'hardwareRevision',
  'imageABI', 'minimumUpdaterABI', 'minimumBootloaderABI', 'imageVersion', 'releaseCounter', 'payloadLength',
  'payloadSHA256', 'payloadKind', 'recoveryProtocol', 'channel', 'minimumAppVersion', 'releaseNotes'].sort();

export function firmwareIdentifier(value: unknown): value is string {
  return typeof value === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}
export function firmwareDigest(value: unknown): value is string { return typeof value === 'string' && /^[0-9a-f]{64}$/.test(value); }
export function firmwareCounter(value: unknown): value is number { return Number.isInteger(value) && (value as number) >= 0 && (value as number) <= 0xffffffff; }
export function firmwareAppVersion(value: unknown): value is string {
  return typeof value === 'string' && /^(0|[1-9]\d{0,4})\.(0|[1-9]\d{0,4})\.(0|[1-9]\d{0,4})$/.test(value);
}
export function compareFirmwareAppVersions(a: string, b: string): number {
  if (!firmwareAppVersion(a) || !firmwareAppVersion(b)) throw new Error('Invalid app version.');
  const left = a.split('.').map(Number), right = b.split('.').map(Number);
  for (let i = 0; i < 3; i++) if (left[i] !== right[i]) return left[i] < right[i] ? -1 : 1;
  return 0;
}
const token = (value: unknown) => typeof value === 'string' && /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(value);
export const canonicalFirmwareManifest = (value: FirmwareManifest) =>
  JSON.stringify(Object.fromEntries(Object.entries(value).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)));
const hex = (value: Uint8Array) => Array.from(value, byte => byte.toString(16).padStart(2, '0')).join('');
async function digest(hash: FirmwareTrust['sha256'], data: Uint8Array) {
  const value = await hash(data);
  if (!(value instanceof Uint8Array) || value.length !== 32) throw new Error('SHA-256 provider returned an invalid digest.');
  return hex(value);
}
function validateManifest(value: unknown): FirmwareManifest {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid firmware manifest.');
  const m = value as Record<string, unknown>;
  if (Object.keys(m).sort().join(',') !== fields.join(',') || m.schemaVersion !== 1 ||
    !firmwareIdentifier(m.packageId) || ![m.keyId, m.signatureAlgorithm, m.hardwareRevision, m.imageABI, m.imageVersion].every(token) ||
    m.model !== 'TimeStick3' || m.chip !== 'AX88279A' || m.payloadKind !== 'inactive-slot-image' || m.recoveryProtocol !== 'tstk-ab-v1' ||
    !['stable', 'beta'].includes(m.channel as string) || !firmwareAppVersion(m.minimumAppVersion) ||
    typeof m.releaseNotes !== 'string' || m.releaseNotes.length > 4000 || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(m.releaseNotes) ||
    ![m.minimumUpdaterABI, m.minimumBootloaderABI, m.releaseCounter].every(firmwareCounter) ||
    !Number.isInteger(m.payloadLength) || (m.payloadLength as number) < 1 || (m.payloadLength as number) > MAX_FIRMWARE_BYTES ||
    !firmwareDigest(m.payloadSHA256)) throw new Error('Unsupported or invalid firmware manifest.');
  return Object.freeze({ ...m }) as FirmwareManifest;
}

export function firmwareSignatureMessage(manifestBytes: Uint8Array): Uint8Array {
  const prefix = new TextEncoder().encode(signingDomain);
  const message = new Uint8Array(prefix.length + manifestBytes.length);
  message.set(prefix); message.set(manifestBytes, prefix.length); return message;
}
/** Verify catalog metadata with exactly the same trust policy used for downloaded packages. */
export async function validateFirmwareManifest(input: Uint8Array, inputSignature: Uint8Array, trust: FirmwareTrust): Promise<FirmwareManifest> {
  if (!(input instanceof Uint8Array) || input.length < 1 || input.length > MAX_FIRMWARE_MANIFEST_BYTES ||
    !(inputSignature instanceof Uint8Array) || inputSignature.length < 1 || inputSignature.length > 512) throw new Error('Invalid signed manifest size.');
  const bytes = Uint8Array.from(input), signature = Uint8Array.from(inputSignature);
  const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  const manifest = validateManifest(JSON.parse(text));
  if (canonicalFirmwareManifest(manifest) !== text) throw new Error('Firmware manifest is not canonically encoded.');
  const trusted = trust.keys.get(manifest.keyId);
  if (!trusted || trusted.algorithm !== manifest.signatureAlgorithm || trusted.signatureBytes !== signature.length) {
    throw new Error('Firmware signing key or algorithm is not trusted.');
  }
  if (await trusted.verify(firmwareSignatureMessage(bytes), signature) !== true) throw new Error('Firmware signature verification failed.');
  return manifest;
}

/** Native import must enforce the same size bound before reading the local file. */
export async function validateFirmwarePackage(input: Uint8Array, trust: FirmwareTrust): Promise<VerifiedFirmwarePackage> {
  if (!(input instanceof Uint8Array) || input.length < 17 || input.length > 16 + MAX_FIRMWARE_MANIFEST_BYTES + 512 + MAX_FIRMWARE_BYTES) {
    throw new Error('Firmware package size is invalid.');
  }
  const bytes = Uint8Array.from(input); // Buffer.slice is a view; always take an owned copy.
  if (!magic.every((byte, index) => bytes[index] === byte)) throw new Error('Select a TimeStick firmware package, not a raw flash image.');
  const header = new DataView(bytes.buffer);
  const manifestLength = header.getUint32(8, true), signatureLength = header.getUint16(12, true);
  if (header.getUint16(14, true) !== 0 || manifestLength < 1 || manifestLength > MAX_FIRMWARE_MANIFEST_BYTES ||
    signatureLength < 1 || signatureLength > 512 || 16 + manifestLength + signatureLength >= bytes.length) throw new Error('Invalid firmware package header.');
  const manifestBytes = bytes.slice(16, 16 + manifestLength);
  const signature = bytes.slice(16 + manifestLength, 16 + manifestLength + signatureLength);
  const manifest = await validateFirmwareManifest(manifestBytes, signature, trust);
  const payload = bytes.slice(16 + manifestLength + signatureLength);
  if (payload.length !== manifest.payloadLength || await digest(trust.sha256, payload) !== manifest.payloadSHA256) {
    throw new Error('Firmware payload length or SHA-256 does not match its signed manifest.');
  }
  const result = Object.freeze({ manifest, fileBytes: bytes.length });
  verified.set(result, { payload, manifestBytes, signature, hash: trust.sha256 });
  return result;
}
export function firmwareAuthentication(pkg: VerifiedFirmwarePackage) {
  const { manifestBytes, signature } = contents(pkg);
  return { manifestBytes: manifestBytes.slice(), signature: signature.slice() };
}
/** Retain the signed container for recovery. A cached copy must be verified again before use. */
export function firmwareContainer(pkg: VerifiedFirmwarePackage): Uint8Array {
  const { payload, manifestBytes, signature } = contents(pkg);
  const bytes = new Uint8Array(16 + manifestBytes.length + signature.length + payload.length);
  bytes.set(magic);
  const header = new DataView(bytes.buffer);
  header.setUint32(8, manifestBytes.length, true); header.setUint16(12, signature.length, true);
  bytes.set(manifestBytes, 16); bytes.set(signature, 16 + manifestBytes.length);
  bytes.set(payload, 16 + manifestBytes.length + signature.length);
  return bytes;
}
function contents(pkg: VerifiedFirmwarePackage) {
  const value = verified.get(pkg);
  if (!value) throw new Error('The firmware package must be cryptographically verified first.');
  return value;
}
export function firmwareChunk(pkg: VerifiedFirmwarePackage, offset: number, length: number): Uint8Array {
  const { payload } = contents(pkg);
  if (!Number.isInteger(offset) || !Number.isInteger(length) || offset < 0 || length < 0 || offset + length > payload.length) throw new Error('Invalid firmware chunk range.');
  return payload.slice(offset, offset + length);
}
export async function firmwarePrefixHash(pkg: VerifiedFirmwarePackage, length: number): Promise<string> {
  const { hash } = contents(pkg);
  return digest(hash, firmwareChunk(pkg, 0, length));
}
