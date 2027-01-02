import { describe, expect, it, vi } from 'vitest';
vi.mock('expo-constants', () => ({ default: { expoConfig: { version: '1.1.11' } } }));
vi.mock('react-native', () => ({ PermissionsAndroid: {}, Platform: { OS: 'web' } }));
import { portableTimeStick } from '../../src/features/timestick/portable-native';

describe('Windows online firmware adapter', () => {
  it('exposes authenticated downloads and installation through the native boundary', async () => {
    const calls: { method: string; args: unknown }[] = [];
    const native = portableTimeStick(async (method, argument) => {
      calls.push({ method, args: JSON.parse(argument) });
      return JSON.stringify(method === 'firmwareTrustedKeys' ? [{ keyId: 'release', algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384 }] : method === 'firmwareVerifySignature');
    }, 'windows');
    expect(await native.firmwareTrustedKeys!()).toHaveLength(1);
    const request = { keyId: 'release', algorithm: 'rsa-pss-sha256-3072', messageBase64: 'AA==', signatureBase64: 'AA==' };
    expect(await native.firmwareVerifySignature!(request)).toBe(true);
    expect(calls).toEqual([{ method: 'firmwareTrustedKeys', args: {} }, { method: 'firmwareVerifySignature', args: request }]);
    expect(native.prepareSignedFirmwareUpdate).toBeTypeOf('function');
    expect(native.signedFirmwareExchange).toBeTypeOf('function');
    await expect(native.prepareSignedFirmwareUpdate!('00001234','cc:47:92:00:12:34','11111111-2222-4333-8444-555555555555','AA==')).rejects.toThrow();
    expect(calls.some(c => c.method === 'prepareSignedUpdate' || c.method === 'writeSigned')).toBe(false);
  });
});
