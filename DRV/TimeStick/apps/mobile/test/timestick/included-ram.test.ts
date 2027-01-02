import { describe, expect, it } from 'vitest';
import { constants, createHash, createPublicKey, verify } from 'node:crypto';
import { includedRAMPackage, INCLUDED_RAM_PACKAGE_SHA256, INCLUDED_RAM_PAYLOAD_SHA256 } from '../../src/features/timestick/included-ram';
import { ramFirmwareTrust, validateSignedRAMPackage, signedRAMContents } from '../../../../packages/timestick-firmware/ram-package';
import { RAM_RELEASE_KEY_ID, RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64 } from '../../../../packages/timestick-firmware/ram-release-authority';
const key = createPublicKey({ key: Buffer.from(RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64, 'base64'), type: 'spki', format: 'der' });
const trust = ramFirmwareTrust(async bytes => new Uint8Array(createHash('sha256').update(bytes).digest()), new Map([[RAM_RELEASE_KEY_ID, {
  algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384,
  verify: async (message: Uint8Array, signature: Uint8Array) => verify('sha256', message, { key, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }, signature),
}]]));
describe('included accessory RAM firmware', () => {
  it('contains the exact signed recovery package under the production RAM authority', async () => {
    const input = JSON.parse(includedRAMPackage()); expect(input.format).toBe('timestick-signed-ram-v1');
    const bytes = Buffer.from(input.packageBase64, 'base64');
    expect(createHash('sha256').update(bytes).digest('hex')).toBe(INCLUDED_RAM_PACKAGE_SHA256);
    const pkg = await validateSignedRAMPackage(bytes, trust);
    expect(pkg.manifest.payloadKind).toBe('volatile-code-data'); expect(pkg.manifest.versionBytes).toBe('01027fa6');
    expect(pkg.manifest.payloadSHA256).toBe(INCLUDED_RAM_PAYLOAD_SHA256);
    expect(pkg.manifest.minimumRAMLoaderABI).toBe(2); expect(pkg.manifest.minimumBootloaderABI).toBe(2);
    expect(signedRAMContents(pkg).payload.length).toBe(72032);
    const tampered = Buffer.from(bytes); tampered[tampered.length - 1] ^= 1;
    await expect(validateSignedRAMPackage(tampered, trust)).rejects.toThrow();
  });
});
