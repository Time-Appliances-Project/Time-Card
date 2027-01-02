import { nativeTimeStick } from './native';
import { firmwareBase64 } from '../../../../../packages/timestick-firmware/catalog';
import { firmwareDigest, type FirmwareTrust, type TrustedFirmwareKey } from './firmware-package';

/** The native module owns trusted public keys. A package cannot provide its own trust anchor. */
export async function nativeFirmwareTrust(): Promise<FirmwareTrust> {
  if (!nativeTimeStick?.firmwareTrustedKeys || !nativeTimeStick.firmwareVerifySignature || !nativeTimeStick.firmwareSHA256) {
    throw new Error('Firmware verification is unavailable on this platform.');
  }
  const native = nativeTimeStick, keys = new Map<string, TrustedFirmwareKey>();
  for (const key of await native.firmwareTrustedKeys!()) {
    if (key.algorithm !== 'rsa-pss-sha256-3072' || key.signatureBytes !== 384 || keys.has(key.keyId)) throw new Error('Invalid native firmware trust configuration.');
    keys.set(key.keyId, Object.freeze({ algorithm: key.algorithm, signatureBytes: key.signatureBytes,
      verify: (message: Uint8Array, signature: Uint8Array) => native.firmwareVerifySignature!({ keyId: key.keyId,
        algorithm: key.algorithm, messageBase64: firmwareBase64(message), signatureBase64: firmwareBase64(signature) }) }));
  }
  return { keys, sha256: async bytes => {
    const hex = await native.firmwareSHA256!({ bytesBase64: firmwareBase64(bytes) });
    if (!firmwareDigest(hex)) throw new Error('Native SHA-256 result is invalid.');
    return Uint8Array.from(hex.match(/../g)!, pair => Number.parseInt(pair, 16));
  } };
}
