import { nativeTimeStick } from './native';
import { nativeFirmwareTrust } from './firmware-crypto';
import { firmwareBase64, decodeFirmwareBase64 } from './firmware-catalog';
import { validateFirmwarePackage } from './firmware-package';
import type { FirmwareDevice } from './firmware-update';

export const includedUpdateHash = '671c2ec566ac42b96cd38c6e435360d539996a8c75fd9ccb0907946810e7e758';
export const includedRecovery = '11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7';
const previous = new Map([
  [22, '7f70c3b0f38cb3ae5f92dfe509ff48cae42f83689ef75174c13cb8084b3619a6'],
  [16, 'e5605d4b8b1b27c37538114d0832eb28645f9325554694cfb2bb13d2d7eb3deb'],
  [21, '79575c47718f6bb04799a34f52c650c274f1cd083811b5f6c75602706edc35e2'],
]);

export function canStartIncluded(d: FirmwareDevice) {
  return d.model === 'TimeStick3' && d.chip === 'AX88279A' && d.hardwareRevision === 'V3' &&
    d.imageABI === 'tstk-rv32-app-v2' && d.recoveryIdentityScope === 'resident-chain-v1' &&
    d.recoveryImageSHA256 === includedRecovery && d.recoveryProtocol === 'tstk-ab-v1' && d.recoveryEntry &&
    d.bootState === 'confirmed' && d.timingIdle && d.cleanupConfirmed && d.releaseCounter === d.confirmedReleaseCounter &&
    d.imageSHA256 === d.confirmedImageSHA256 && previous.get(d.releaseCounter) === d.imageSHA256;
}

export async function loadIncludedUpdate() {
  const native = nativeTimeStick;
  if (!native?.includedFirmwarePackage || !native.verifyIncludedFirmwareSignature) throw new Error('The included firmware bundle is unavailable.');
  const bytes = decodeFirmwareBase64(await native.includedFirmwarePackage(), 116000);
  const { sha256 } = await nativeFirmwareTrust();
  const hash = Array.from(await sha256(bytes), b => b.toString(16).padStart(2, '0')).join('');
  if (hash !== includedUpdateHash) throw new Error('The included firmware package has changed.');
  // The native verifier checks RSA-PSS on the pinned bundle and matches these exact signed bytes.
  return validateFirmwarePackage(bytes, { sha256, keys: new Map([['timestick-persistent-2026-01', {
    algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384, verify: (message, signature) =>
      native.verifyIncludedFirmwareSignature!(firmwareBase64(message), firmwareBase64(signature)),
  }]]) });
}
