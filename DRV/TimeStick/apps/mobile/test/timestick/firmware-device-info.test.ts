import { describe, expect, it } from 'vitest';
import { deviceInfo, unavailableDeviceMAC } from '../../../../packages/timestick-client/update-wire';

function query(caps: number, bootState = 1) {
  const b = new Uint8Array(278), v = new DataView(b.buffer);
  v.setUint16(2, 2, true); v.setUint32(4, caps, true);
  v.setUint16(8, 1, true); v.setUint16(10, 1, true); v.setUint32(12, 98304, true);
  v.setUint16(16, 256, true); v.setUint16(18, 2048, true); b[20] = bootState; b[22] = b[23] = 1;
  b.set([0xcc, 0x47, 0x92, 0, 0x0f, 0x37], 32);
  for (const [offset, token] of [[38, '00000F37'], [70, 'TimeStick3'], [86, 'AX88279A'], [102, 'V3'],
    [118, 'tstk-rv32-app-v2'], [150, '1.0.1']] as const) b.set(new TextEncoder().encode(token), offset);
  b.fill(0x5a, 182); return b;
}
describe('persistent updater capability decoding', () => {
  it('recognizes an explicit unsupported RAM reply without granting update capabilities', () => {
    const b = query(0); b[0] = 2; b.fill(0, 150);
    expect(unavailableDeviceMAC(b)).toBe('cc:47:92:00:0f:37');
    expect(() => deviceInfo(b, 1000)).toThrow();
    for (const [offset, value] of [[0, 0], [1, 1], [2, 3], [3, 1], [4, 16], [7, 128], [32, 1]]) {
      const invalid = b.slice(); invalid[offset] = value;
      expect(unavailableDeviceMAC(invalid)).toBeNull();
    }
    expect(unavailableDeviceMAC(b.slice(0, -1))).toBeNull();
    b.fill(0, 32, 38); expect(unavailableDeviceMAC(b)).toBeNull();
  });
  it('accepts the actual confirmation-only trial response without granting staging', () => {
    const info = deviceInfo(query(16), 1000);
    expect(info).toMatchObject({ trialConfirmation: true, inactiveSlotStaging: false,
      atomicActivation: false, protectedRecovery: false, trialBootRollback: false, bootState: 'trial' });
  });
  it('labels old factory-only identities without upgrading their qualification scope', () => {
    const b = query(15, 2); new DataView(b.buffer).setUint16(2, 1, true);
    expect(deviceInfo(b, 1000).recoveryIdentityScope).toBe('factory-only-v1');
    expect(deviceInfo(query(16), 1000).recoveryIdentityScope).toBe('resident-chain-v1');
  });
  it('does not infer confirmation from the legacy staging flags', () => {
    expect(deviceInfo(query(15, 2), 1000).trialConfirmation).toBe(false);
    expect(deviceInfo(query(31), 1000).trialConfirmation).toBe(true);
  });
  it('decodes explicit recovery entry without granting slot writes', () => {
    expect(deviceInfo(query(48, 0), 1000)).toMatchObject({ recoveryEntry: true, trialConfirmation: true, inactiveSlotStaging: false });
    expect(deviceInfo(query(15, 2), 1000).recoveryEntry).toBe(false);
  });
  it('rejects unknown capability bits, malformed replies and invalid observation times', () => {
    for (const caps of [64, 0x80000000, 0xffffffff]) expect(() => deviceInfo(query(caps), 1000)).toThrow();
    for (const time of [-1, NaN, Infinity]) expect(() => deviceInfo(query(16), time)).toThrow();
    expect(() => deviceInfo(query(16).slice(0, -1), 1000)).toThrow();
  });
  it('admits recovery hold only for the pinned resident image in idle recovery', () => {
    const b = query(15, 2);
    b.set(Uint8Array.from('11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7'.match(/../g)!, x => parseInt(x, 16)), 246);
    expect(deviceInfo(b, 1000).recoveryBootHold).toBe(true);
    for (const [at, value] of [[2, 1], [20, 0], [20, 1], [22, 0], [23, 0], [246, 0]]) {
      const changed = b.slice(); changed[at] = value;
      expect(deviceInfo(changed, 1000).recoveryBootHold).toBe(false);
    }
  });
});
