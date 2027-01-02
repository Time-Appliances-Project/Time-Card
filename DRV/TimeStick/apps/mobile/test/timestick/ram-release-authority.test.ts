import { describe, expect, it } from 'vitest';
import { constants, createHash, createPublicKey, verify } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { portableRAMReleaseTrust } from '../../../../packages/timestick-client/ram-release-trust';
import { NativePort } from '../../../../packages/timestick-client/port';
import { RAM_RELEASE_KEY_ID, RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64, RAM_RELEASE_PUBLIC_KEY_SHA256 } from '../../../../packages/timestick-firmware/ram-release-authority';
import { RAM_SIGNING_DOMAIN, validateSignedRAMManifest } from '../../../../packages/timestick-firmware/ram-package';
import fixture from './fixtures/ram-release-authority.json';
const publicDER = Buffer.from(RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64, 'base64');
const key = createPublicKey({ key: publicDER, type: 'spki', format: 'der' });
describe('production RAM release authority', () => {
  it('pins the approved public key consistently across Apple and the portable client', () => {
    expect(createHash('sha256').update(publicDER).digest('hex')).toBe(RAM_RELEASE_PUBLIC_KEY_SHA256);
    expect(readFileSync('../../Apple/TimeStickSignedRAMPackage.swift', 'utf8')).toContain(RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64);
  });
  it('verifies the public non-executable fixture and rejects tampering, wrong domains and nonboolean native results', async () => {
    let calls = 0, wrongType = false;
    const trust = portableRAMReleaseTrust(new NativePort(async (method, argument) => {
      const a = JSON.parse(argument); expect(method).toBe('ramVerifySignature'); calls++;
      expect(a.keyId).toBe(RAM_RELEASE_KEY_ID);
      const valid = verify('sha256', Buffer.from(a.messageBase64, 'base64'), { key, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }, Buffer.from(a.signatureBase64, 'base64'));
      return JSON.stringify(wrongType ? 'true' : valid);
    }));
    const proof = Buffer.from(fixture.signatureBase64, 'base64'), message = Buffer.from(fixture.messageBase64, 'base64'), verifier = trust.keys.get(RAM_RELEASE_KEY_ID)!;
    expect(await verifier.verify(message, proof)).toBe(true);
    const altered = Buffer.from(message); altered[altered.length - 1] ^= 1;
    expect(await verifier.verify(altered, proof)).toBe(false);
    expect(await verifier.verify(Buffer.from('TimeStick firmware package v1\nwrong-purpose'), proof)).toBe(false); expect(calls).toBe(2);
    wrongType = true; expect(await verifier.verify(message, proof)).toBe(false);
    // This fixture is deliberately not JSON and can never authorize any payload.
    await expect(validateSignedRAMManifest(message.subarray(Buffer.byteLength(RAM_SIGNING_DOMAIN)), proof, trust)).rejects.toThrow();
  });
});
