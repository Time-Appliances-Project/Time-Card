import { describe, expect, it, vi } from 'vitest';
import { canonicalRAMManifest, ramFirmwareTrust, requireRAMAppVersion, signedRAMContents, validateSignedRAMPackage } from '../../../../packages/timestick-firmware/ram-package';
import { firmwareSignatureMessage } from '../../../../packages/timestick-firmware/package';
import { ramContainer, ramHash, ramTestTrust, signedRAMFixture } from './signed-ram-fixture';

describe('signed RAM release package', () => {
  it('verifies RSA-PSS and retains immutable authenticated contents', async () => {
    const f = signedRAMFixture(), pkg = await validateSignedRAMPackage(f.bytes, ramTestTrust);
    expect(pkg.manifest).toEqual(f.manifest); expect(Object.isFrozen(pkg.manifest)).toBe(true);
    f.bytes.fill(0); const contents = signedRAMContents(pkg); contents.payload.fill(0); contents.manifestBytes.fill(0);
    expect(signedRAMContents(pkg).payload).toEqual(f.payload);
    expect(() => requireRAMAppVersion(pkg, '1.1.0')).toThrow('Update Time Card Studio');
    expect(() => requireRAMAppVersion(pkg, '1.1.1')).not.toThrow();
  });
  it('defaults to no trusted keys and requires the RAM trust purpose', async () => {
    const f = signedRAMFixture();
    await expect(validateSignedRAMPackage(f.bytes, ramFirmwareTrust(async b => ramHash(b)))).rejects.toThrow('not trusted');
    await expect(validateSignedRAMPackage(f.bytes, { ...ramTestTrust, purpose: 'persistent' } as any)).rejects.toThrow('authorization');
    expect(() => signedRAMContents({ manifest: f.manifest, fileBytes: f.bytes.length })).toThrow('Cryptographically');
  });
  it('isolates signed RAM from persistent package signatures', async () => {
    const f = signedRAMFixture();
    await expect(validateSignedRAMPackage(ramContainer(canonicalRAMManifest(f.manifest), f.payload, firmwareSignatureMessage), ramTestTrust)).rejects.toThrow('signature');
    f.bytes.set(new TextEncoder().encode('TSTKFW01'));
    await expect(validateSignedRAMPackage(f.bytes, ramTestTrust)).rejects.toThrow('persistent');
  });
  it.each([
    ['unknown field', (m: any) => { m.extra = 1; }], ['minimum RAM ABI', (m: any) => { m.minimumRAMLoaderABI = 1; }],
    ['release overflow', (m: any) => { m.releaseCounter = 0x100000000; }], ['zero release', (m: any) => { m.releaseCounter = 0; }],
    ['misaligned code', (m: any) => { m.codeLength = 133; m.payloadLength++; }], ['oversize data', (m: any) => { m.dataLength = 4100; }],
    ['C1 notes', (m: any) => { m.releaseNotes = '\u0085'; }], ['unpaired surrogate', (m: any) => { m.releaseNotes = '\ud800'; }],
    ['oversize UTF8 notes', (m: any) => { m.releaseNotes = '界'.repeat(171); }], ['uppercase package UUID', (m: any) => { m.packageId = m.packageId.toUpperCase(); }],
    ['trailing identifier LF', (m: any) => { m.imageABI += '\n'; }], ['trailing UUID LF', (m: any) => { m.packageId += '\n'; }],
    ['trailing app version LF', (m: any) => { m.minimumAppVersion += '\n'; }],
  ])('rejects %s before signature work', async (_name, mutate) => {
    const f = signedRAMFixture(), m = { ...f.manifest }; mutate(m);
    const verify = vi.fn(async () => true), trust = { ...ramTestTrust, keys: new Map([['test-ram', { algorithm: m.signatureAlgorithm, signatureBytes: 384, verify }]]) };
    await expect(validateSignedRAMPackage(ramContainer(canonicalRAMManifest(m), f.payload), trust)).rejects.toThrow('manifest'); expect(verify).not.toHaveBeenCalled();
  });
  it.each(['order', 'duplicate', 'escaped-identifier', 'whitespace'])('rejects noncanonical %s', async kind => {
    const f = signedRAMFixture(), text = canonicalRAMManifest(f.manifest);
    const changed = kind === 'order' ? JSON.stringify(Object.fromEntries(Object.entries(f.manifest).reverse())) : kind === 'duplicate' ? text.replace('{', '{"channel":"stable",') : kind === 'escaped-identifier' ? text.replace('AX88279A', '\\u0041X88279A') : ` ${text}`;
    await expect(validateSignedRAMPackage(ramContainer(changed, f.payload), ramTestTrust)).rejects.toThrow('canonically');
  });
  it('rejects altered payload, signature and a separately signed wrong version', async () => {
    const f = signedRAMFixture(), altered = f.bytes.slice(); altered[altered.length - 1] ^= 1;
    await expect(validateSignedRAMPackage(altered, ramTestTrust)).rejects.toThrow('payload');
    const badSignature = f.bytes.slice(); badSignature[16 + new TextEncoder().encode(canonicalRAMManifest(f.manifest)).length] ^= 1;
    await expect(validateSignedRAMPackage(badSignature, ramTestTrust)).rejects.toThrow('signature');
    await expect(validateSignedRAMPackage(signedRAMFixture({ versionBytes: '00000000' }).bytes, ramTestTrust)).rejects.toThrow('version');
  });
  it('owns bytes before asynchronous verification', async () => {
    const f = signedRAMFixture(), copied = f.payload.slice(), trust = { ...ramTestTrust, sha256: async (b: Uint8Array) => { f.bytes.fill(0); return ramHash(b); } };
    const pkg = await validateSignedRAMPackage(f.bytes, trust); expect(signedRAMContents(pkg).payload).toEqual(copied);
  });
  it('rejects invalid hash providers and malformed UTF8 or container bounds', async () => {
    const f = signedRAMFixture();
    await expect(validateSignedRAMPackage(f.bytes, { ...ramTestTrust, sha256: async () => new Uint8Array(31) })).rejects.toThrow('hash provider');
    const bad = f.bytes.slice(); bad[16] = 255; await expect(validateSignedRAMPackage(bad, ramTestTrust)).rejects.toThrow();
    const header = f.bytes.slice(); header[14] = 1; await expect(validateSignedRAMPackage(header, ramTestTrust)).rejects.toThrow('header');
    await expect(validateSignedRAMPackage(new Uint8Array(76177), ramTestTrust)).rejects.toThrow('size');
  });
});
