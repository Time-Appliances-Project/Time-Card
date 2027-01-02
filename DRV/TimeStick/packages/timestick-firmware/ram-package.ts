import { compareFirmwareAppVersions, firmwareAppVersion, firmwareCounter, firmwareDigest,
  type FirmwareTrust, type TrustedFirmwareKey } from './package';

/** Signed RAM releases are a separate purpose from persistent TSTKFW01 packages. */
export const RAM_PACKAGE_MAGIC = 'TSTKRM01';
export const RAM_SIGNING_DOMAIN = 'TimeStick RAM firmware package v1\n';
export const MAX_RAM_MANIFEST_BYTES = 2048;
export const MAX_SIGNED_RAM_BYTES = 16 + MAX_RAM_MANIFEST_BYTES + 384 + 0x12000;
export type RAMManifest = Readonly<{
  bssLength: number; channel: 'stable' | 'beta'; chip: 'AX88279A'; codeLength: number; dataLength: number;
  hardwareRevision: string; imageABI: string; imageVersion: string; keyId: string; minimumAppVersion: string;
  minimumBootloaderABI: number; minimumRAMLoaderABI: number; model: 'TimeStick3'; packageId: string;
  payloadKind: 'volatile-code-data'; payloadLength: number; payloadSHA256: string; releaseCounter: number;
  releaseNotes: string; schemaVersion: 1; signatureAlgorithm: 'rsa-pss-sha256-3072'; versionBytes: string;
}>;
export type RAMFirmwareTrust = FirmwareTrust & Readonly<{ purpose: 'volatile-ram' }>;
/** No keys are admitted by default. An explicit RAM release policy must supply them. */
export function ramFirmwareTrust(sha256: FirmwareTrust['sha256'], keys: ReadonlyMap<string, TrustedFirmwareKey> = new Map()): RAMFirmwareTrust {
  return { purpose: 'volatile-ram', sha256, keys };
}
export type VerifiedRAMPackage = Readonly<{ manifest: RAMManifest; fileBytes: number }>;
const verified = new WeakMap<VerifiedRAMPackage, { manifestBytes: Uint8Array; manifestHash: Uint8Array; signature: Uint8Array; payload: Uint8Array }>();
const fields = ['bssLength', 'channel', 'chip', 'codeLength', 'dataLength', 'hardwareRevision', 'imageABI', 'imageVersion',
  'keyId', 'minimumAppVersion', 'minimumBootloaderABI', 'minimumRAMLoaderABI', 'model', 'packageId', 'payloadKind',
  'payloadLength', 'payloadSHA256', 'releaseCounter', 'releaseNotes', 'schemaVersion', 'signatureAlgorithm', 'versionBytes'];
const token = (value: unknown, maximum: number) => typeof value === 'string' && value.length <= maximum && value.trim() === value && /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(value);
const abi = (value: unknown) => firmwareCounter(value) && value <= 65535;
const wordLength = (value: unknown, minimum: number, maximum: number) => Number.isInteger(value) && (value as number) >= minimum && (value as number) <= maximum && (value as number) % 4 === 0;
const hex = (bytes: Uint8Array) => Array.from(bytes, n => n.toString(16).padStart(2, '0')).join('');
export const canonicalRAMManifest = (m: RAMManifest) => JSON.stringify(Object.fromEntries(Object.entries(m).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)));
export function ramSignatureMessage(manifest: Uint8Array) {
  const domain = new TextEncoder().encode(RAM_SIGNING_DOMAIN), bytes = new Uint8Array(domain.length + manifest.length);
  bytes.set(domain); bytes.set(manifest, domain.length); return bytes;
}
function parseManifest(input: unknown): RAMManifest {
  if (!input || typeof input !== 'object' || Array.isArray(input)) throw new Error('Invalid signed RAM manifest.');
  const m = input as Record<string, unknown>;
  if (Object.keys(m).sort().join(',') !== fields.join(',') || m.schemaVersion !== 1 || m.payloadKind !== 'volatile-code-data' ||
    m.model !== 'TimeStick3' || m.chip !== 'AX88279A' || m.signatureAlgorithm !== 'rsa-pss-sha256-3072' ||
    !token(m.hardwareRevision, 15) || !token(m.imageABI, 31) || !token(m.imageVersion, 31) || !token(m.keyId, 64) ||
    typeof m.packageId !== 'string' || m.packageId.length !== 36 || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(m.packageId) ||
    !['stable', 'beta'].includes(m.channel as string) || !firmwareAppVersion(m.minimumAppVersion) || m.minimumAppVersion.trim() !== m.minimumAppVersion ||
    !abi(m.minimumBootloaderABI) || !abi(m.minimumRAMLoaderABI) || (m.minimumRAMLoaderABI as number) < 2 ||
    !firmwareCounter(m.releaseCounter) || m.releaseCounter === 0 || !firmwareDigest(m.payloadSHA256) || m.payloadSHA256.length !== 64 ||
    !wordLength(m.codeLength, 132, 0x11000) || !wordLength(m.dataLength, 4, 0x1000) ||
    !Number.isInteger(m.bssLength) || (m.bssLength as number) < (m.dataLength as number) || (m.bssLength as number) > 0x3400 ||
    m.payloadLength !== (m.codeLength as number) + (m.dataLength as number) ||
    typeof m.versionBytes !== 'string' || m.versionBytes.length !== 8 || !/^[0-9a-f]{8}$/.test(m.versionBytes) ||
    typeof m.releaseNotes !== 'string' || new TextEncoder().encode(m.releaseNotes).length > 512 ||
    new TextDecoder().decode(new TextEncoder().encode(m.releaseNotes)) !== m.releaseNotes ||
    /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/.test(m.releaseNotes)) throw new Error('Unsupported signed RAM manifest.');
  return Object.freeze({ ...m }) as RAMManifest;
}
async function digest(bytes: Uint8Array, trust: RAMFirmwareTrust) {
  const hash = await trust.sha256(bytes);
  if (!(hash instanceof Uint8Array) || hash.length !== 32) throw new Error('Invalid RAM hash provider result.');
  return Uint8Array.from(hash);
}
export async function validateSignedRAMManifest(input: Uint8Array, signature: Uint8Array, trust: RAMFirmwareTrust): Promise<RAMManifest> {
  if (trust.purpose !== 'volatile-ram' || !(input instanceof Uint8Array) || input.length < 1 || input.length > MAX_RAM_MANIFEST_BYTES ||
    !(signature instanceof Uint8Array) || signature.length !== 384) throw new Error('Invalid signed RAM authorization.');
  const bytes = Uint8Array.from(input), proof = Uint8Array.from(signature);
  const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes), manifest = parseManifest(JSON.parse(text));
  if (canonicalRAMManifest(manifest) !== text) throw new Error('RAM manifest is not canonically encoded.');
  const key = trust.keys.get(manifest.keyId);
  if (!key || key.algorithm !== manifest.signatureAlgorithm || key.signatureBytes !== 384) throw new Error('RAM release signing key is not trusted.');
  if (await key.verify(ramSignatureMessage(bytes), proof) !== true) throw new Error('RAM release signature verification failed.');
  return manifest;
}
export async function validateSignedRAMPackage(input: Uint8Array, trust: RAMFirmwareTrust): Promise<VerifiedRAMPackage> {
  if (!(input instanceof Uint8Array) || input.length < 17 || input.length > MAX_SIGNED_RAM_BYTES) throw new Error('Signed RAM package exceeds its size limit.');
  const bytes = Uint8Array.from(input), header = new DataView(bytes.buffer);
  if (new TextDecoder().decode(bytes.slice(0, 8)) !== RAM_PACKAGE_MAGIC) throw new Error('Select a signed RAM package, not a persistent update or raw image.');
  const manifestLength = header.getUint32(8, true), signatureLength = header.getUint16(12, true);
  if (header.getUint16(14, true) !== 0 || manifestLength < 1 || manifestLength > MAX_RAM_MANIFEST_BYTES || signatureLength !== 384 ||
    16 + manifestLength + signatureLength >= bytes.length) throw new Error('Invalid signed RAM container header.');
  const manifestBytes = bytes.slice(16, 16 + manifestLength), signature = bytes.slice(16 + manifestLength, 16 + manifestLength + signatureLength);
  const manifest = await validateSignedRAMManifest(manifestBytes, signature, trust), payload = bytes.slice(16 + manifestLength + signatureLength);
  if (payload.length !== manifest.payloadLength || hex(await digest(payload, trust)) !== manifest.payloadSHA256 ||
    hex(payload.slice(manifest.codeLength, manifest.codeLength + 4)) !== manifest.versionBytes) throw new Error('Signed RAM payload hash, length or version differs from its manifest.');
  const result = Object.freeze({ manifest, fileBytes: bytes.length });
  verified.set(result, { manifestBytes, manifestHash: await digest(manifestBytes, trust), signature, payload }); return result;
}
export function signedRAMContents(pkg: VerifiedRAMPackage) {
  const value = verified.get(pkg);
  if (!value) throw new Error('Cryptographically verify the RAM package before use.');
  return { manifestBytes: value.manifestBytes.slice(), manifestHash: value.manifestHash.slice(), signature: value.signature.slice(), payload: value.payload.slice() };
}
export function signedRAMContainer(pkg: VerifiedRAMPackage): Uint8Array {
  const { manifestBytes, signature, payload } = signedRAMContents(pkg);
  const bytes = new Uint8Array(16 + manifestBytes.length + signature.length + payload.length), view = new DataView(bytes.buffer);
  bytes.set(new TextEncoder().encode(RAM_PACKAGE_MAGIC)); view.setUint32(8, manifestBytes.length, true); view.setUint16(12, signature.length, true);
  bytes.set(manifestBytes, 16); bytes.set(signature, 16 + manifestBytes.length); bytes.set(payload, 16 + manifestBytes.length + signature.length); return bytes;
}
export function requireRAMAppVersion(pkg: VerifiedRAMPackage, appVersion: string) {
  signedRAMContents(pkg);
  if (compareFirmwareAppVersions(appVersion, pkg.manifest.minimumAppVersion) < 0) throw new Error('Update Time Card Studio before loading this RAM release.');
}
