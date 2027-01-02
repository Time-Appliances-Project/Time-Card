import { RAM_RELEASE_KEY_ID } from '../timestick-firmware/ram-release-authority';
import { ramFirmwareTrust, RAM_SIGNING_DOMAIN } from '../timestick-firmware/ram-package';
import { base64, type NativePort } from './port';

export const ramReleaseKeys = () => [{ keyId: RAM_RELEASE_KEY_ID, algorithm: 'rsa-pss-sha256-3072' as const, signatureBytes: 384 as const }];
export function portableRAMReleaseTrust(port: NativePort) {
  const domain = new TextEncoder().encode(RAM_SIGNING_DOMAIN);
  return ramFirmwareTrust(async bytes => {
    const digest = await port.call<string>('sha256', { bytesBase64: base64(bytes) });
    if (digest.length !== 64 || !/^[0-9a-f]{64}$/.test(digest)) throw new Error('Invalid native RAM hash result.');
    return Uint8Array.from(digest.match(/../g)!, value => parseInt(value, 16));
  }, new Map([[RAM_RELEASE_KEY_ID, {
    algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384,
    verify: async (message, signature) => {
      if (message.length <= domain.length || message.length > domain.length + 2048 || signature.length !== 384 || !domain.every((byte, at) => message[at] === byte)) return false;
      return await port.call<unknown>('ramVerifySignature', { keyId: RAM_RELEASE_KEY_ID, algorithm: 'rsa-pss-sha256-3072', messageBase64: base64(message), signatureBase64: base64(signature) }) === true;
    },
  }]]));
}
