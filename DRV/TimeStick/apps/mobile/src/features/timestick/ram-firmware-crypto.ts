import { ramFirmwareTrust, type RAMFirmwareTrust } from '../../../../../packages/timestick-firmware/ram-package';
import { firmwareBase64 } from '../../../../../packages/timestick-firmware/catalog';
import { type TrustedFirmwareKey } from '../../../../../packages/timestick-firmware/package';
import { nativeTimeStick } from './native';

/** Never reuse persistent keys or a persistent-domain signature verifier. */
export async function nativeRAMFirmwareTrust(): Promise<RAMFirmwareTrust> {
  const native = nativeTimeStick;
  if (!native?.ramFirmwareTrustedKeys || !native.ramFirmwareVerifySignature || !native.firmwareSHA256) throw new Error('Signed RAM release verification is unavailable on this platform.');
  const keys = new Map<string, TrustedFirmwareKey>();
  for (const key of await native.ramFirmwareTrustedKeys()) {
    if (key.algorithm !== 'rsa-pss-sha256-3072' || key.signatureBytes !== 384 || keys.has(key.keyId)) throw new Error('Invalid native RAM signing policy.');
    keys.set(key.keyId, { algorithm: key.algorithm, signatureBytes: 384, verify: (message, signature) => native.ramFirmwareVerifySignature!({
      keyId: key.keyId, algorithm: key.algorithm, messageBase64: firmwareBase64(message), signatureBase64: firmwareBase64(signature) }) });
  }
  return ramFirmwareTrust(async bytes => {
    const hash = await native.firmwareSHA256!({ bytesBase64: firmwareBase64(bytes) });
    if (hash.length !== 64 || !/^[0-9a-f]{64}$/.test(hash)) throw new Error('Invalid native RAM hash result.');
    return Uint8Array.from(hash.match(/../g)!, pair => parseInt(pair, 16));
  }, keys);
}
