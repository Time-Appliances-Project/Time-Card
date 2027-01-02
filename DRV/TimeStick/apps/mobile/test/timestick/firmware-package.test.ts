import { describe, expect, it } from 'vitest';
import { canonicalFirmwareManifest, firmwareChunk, MAX_FIRMWARE_BYTES, validateFirmwareManifest, validateFirmwarePackage } from '../../src/features/timestick/firmware-package';
import { fixture, signedContainer, trust } from './firmware-fixture';

describe('signed firmware package', () => {
  it('verifies real RSA3072-PSS/SHA256 signatures and returns owned payload copies', async () => {
    const f = fixture(), pkg = await validateFirmwarePackage(f.bytes, trust);
    expect(pkg.manifest).toEqual(f.manifest);
    expect(await validateFirmwareManifest(new TextEncoder().encode(f.manifestJSON), f.signature, trust)).toEqual(f.manifest);
    const part = firmwareChunk(pkg, 0, 32); part.fill(0);
    expect(firmwareChunk(pkg, 0, 32)).toEqual(f.payload.slice(0, 32));
    expect(() => firmwareChunk({ manifest: f.manifest, fileBytes: f.bytes.length }, 0, 1)).toThrow(/verified/);
  });
  it('rejects payload or signature corruption and wrong or revoked signing keys', async () => {
    const f = fixture(), payload = f.bytes.slice(), signature = f.bytes.slice();
    payload[payload.length - 1] ^= 1; signature[16 + new TextEncoder().encode(f.manifestJSON).length] ^= 1;
    await expect(validateFirmwarePackage(payload, trust)).rejects.toThrow(/SHA-256/);
    await expect(validateFirmwarePackage(signature, trust)).rejects.toThrow(/signature/);
    await expect(validateFirmwarePackage(f.bytes, { ...trust, keys: new Map() })).rejects.toThrow(/not trusted/);
    await expect(validateFirmwarePackage(fixture({ signatureAlgorithm: 'unapproved' }).bytes, trust)).rejects.toThrow(/not trusted/);
  });
  it('rejects malformed containers, oversized lengths and raw vendor images before verification', async () => {
    const f = fixture(), badHeader = f.bytes.slice(); new DataView(badHeader.buffer).setUint32(8, 0xffffffff, true);
    await expect(validateFirmwarePackage(badHeader, trust)).rejects.toThrow(/header/);
    await expect(validateFirmwarePackage(new Uint8Array(MAX_FIRMWARE_BYTES + 20000), trust)).rejects.toThrow(/size/);
    await expect(validateFirmwarePackage(new Uint8Array(256), trust)).rejects.toThrow(/raw flash/);
    await expect(validateFirmwarePackage(f.bytes.slice(0, -1), trust)).rejects.toThrow(/length/);
  });
  it('rejects ambiguous signed JSON, unsupported targets and undeclared manifest fields', async () => {
    const f = fixture();
    const duplicate = f.manifestJSON.replace('"releaseCounter":2', '"releaseCounter":1,"releaseCounter":2');
    await expect(validateFirmwarePackage(signedContainer(duplicate, f.payload).bytes, trust)).rejects.toThrow(/canonically/);
    const extra = JSON.stringify({ ...f.manifest, updateBootROM: true });
    await expect(validateFirmwarePackage(signedContainer(extra, f.payload).bytes, trust)).rejects.toThrow(/manifest/);
    await expect(validateFirmwarePackage(fixture({ chip: 'AX88179B' as 'AX88279A' }).bytes, trust)).rejects.toThrow(/manifest/);
    await expect(validateFirmwarePackage(fixture({ minimumAppVersion: '1.01.1' }).bytes, trust)).rejects.toThrow(/manifest/);
    await expect(validateFirmwarePackage(fixture({ releaseNotes: 'bad\u0000notes' }).bytes, trust)).rejects.toThrow(/manifest/);
  });
  it('does not read a mutable Buffer view after asynchronous signature verification begins', async () => {
    const f = fixture(), mutable = Buffer.from(f.bytes);
    let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    const key = trust.keys.get('test-release')!;
    const task = validateFirmwarePackage(mutable, { ...trust, keys: new Map([['test-release', { ...key,
      verify: async (message, signature) => { await gate; return key.verify(message, signature); } }]]) });
    mutable.fill(0); release();
    const pkg = await task;
    expect(canonicalFirmwareManifest(pkg.manifest)).toBe(f.manifestJSON);
    expect(firmwareChunk(pkg, 0, f.payload.length)).toEqual(f.payload);
  });
});
