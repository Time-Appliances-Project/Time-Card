import { beforeEach, describe, expect, it, vi } from 'vitest';
const native = vi.hoisted(() => ({ ramFirmwareTrustedKeys: vi.fn(), ramFirmwareVerifySignature: vi.fn(), firmwareSHA256: vi.fn(), firmwareTrustedKeys: vi.fn(), firmwareVerifySignature: vi.fn() }));
vi.mock('../../src/features/timestick/native', () => ({ nativeTimeStick: native }));
import { nativeRAMFirmwareTrust } from '../../src/features/timestick/ram-firmware-crypto';
describe('independent native RAM trust adapter', () => {
  beforeEach(() => { vi.resetAllMocks(); native.ramFirmwareTrustedKeys.mockResolvedValue([]); });
  it('keeps the default empty and never inherits persistent key authority', async () => {
    native.firmwareTrustedKeys.mockResolvedValue([{ keyId: 'persistent', algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384 }]);
    const trust = await nativeRAMFirmwareTrust(); expect(trust.purpose).toBe('volatile-ram'); expect(trust.keys.size).toBe(0); expect(native.firmwareTrustedKeys).not.toHaveBeenCalled();
  });
  it('calls only the RAM-domain verifier and validates native hashes', async () => {
    native.ramFirmwareTrustedKeys.mockResolvedValue([{ keyId: 'ram-test-only', algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384 }]);
    native.ramFirmwareVerifySignature.mockResolvedValue(true); native.firmwareSHA256.mockResolvedValue('aa'.repeat(32));
    const trust = await nativeRAMFirmwareTrust(); expect(await trust.keys.get('ram-test-only')!.verify(Uint8Array.of(1), Uint8Array.of(2))).toBe(true);
    expect(native.ramFirmwareVerifySignature).toHaveBeenCalledWith({ keyId: 'ram-test-only', algorithm: 'rsa-pss-sha256-3072', messageBase64: 'AQ==', signatureBase64: 'Ag==' });
    expect(native.firmwareVerifySignature).not.toHaveBeenCalled(); expect(await trust.sha256(Uint8Array.of(1))).toEqual(new Uint8Array(32).fill(0xaa));
    native.firmwareSHA256.mockResolvedValue('aa'.repeat(32) + '\n'); await expect(trust.sha256(Uint8Array.of(1))).rejects.toThrow('hash');
  });
});
