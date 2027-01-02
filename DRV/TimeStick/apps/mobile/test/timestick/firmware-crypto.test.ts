import { beforeEach, describe, expect, it, vi } from 'vitest';
const native = vi.hoisted(() => ({ firmwareTrustedKeys: vi.fn(), firmwareVerifySignature: vi.fn(), firmwareSHA256: vi.fn() }));
vi.mock('../../src/features/timestick/native', () => ({ nativeTimeStick: native }));
import { nativeFirmwareTrust } from '../../src/features/timestick/firmware-crypto';
describe('native firmware trust adapter', () => {
  beforeEach(() => { vi.resetAllMocks(); native.firmwareTrustedKeys.mockResolvedValue([]); });
  it('starts with no trust anchors when no native release keys have been approved', async () => {
    expect((await nativeFirmwareTrust()).keys.size).toBe(0);
    expect(native.firmwareVerifySignature).not.toHaveBeenCalled();
  });
  it('uses native pinned key IDs and strict byte encoding', async () => {
    native.firmwareTrustedKeys.mockResolvedValue([{ keyId: 'approved-release', algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384 }]);
    native.firmwareVerifySignature.mockResolvedValue(true); native.firmwareSHA256.mockResolvedValue('aa'.repeat(32));
    const trust = await nativeFirmwareTrust();
    expect(await trust.keys.get('approved-release')!.verify(Uint8Array.of(1, 2, 3), Uint8Array.of(4))).toBe(true);
    expect(native.firmwareVerifySignature).toHaveBeenCalledWith({ keyId: 'approved-release', algorithm: 'rsa-pss-sha256-3072', messageBase64: 'AQID', signatureBase64: 'BA==' });
    expect(await trust.sha256(Uint8Array.of(1))).toEqual(new Uint8Array(32).fill(0xaa));
    expect(native.firmwareSHA256).toHaveBeenCalledWith({ bytesBase64: 'AQ==' });
    native.firmwareSHA256.mockResolvedValue('not-a-hash');
    await expect(trust.sha256(Uint8Array.of(1))).rejects.toThrow(/SHA-256/);
  });
});
