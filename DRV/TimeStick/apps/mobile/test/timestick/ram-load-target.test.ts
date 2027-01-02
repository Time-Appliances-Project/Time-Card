import { describe, expect, it, vi } from 'vitest';
import { discoverRAMLoadTarget, loadRAMForSelectedDevice, selectedRAMLoadTarget } from '../../src/features/timestick/ram-load-target';
import { requireRAMLoadTarget } from '../../../../packages/timestick-client/ram-input';
import type { NativeTimeStick, RAMFirmwareSummary } from '../../src/features/timestick/native';
import type { RAMReleaseDevice } from '../../../../packages/timestick-firmware/ram-catalog';
const summary: RAMFirmwareSummary = { mac: '', version: '010265a4', sha256: 'aa'.repeat(32), bytes: 136, storage: 'ram', packageKind: 'signed', hardwareRevision: 'V3', imageABI: 'tstk-tvr1-rv32-v1' };
const device: RAMReleaseDevice = { model: 'TimeStick3', chip: 'AX88279A', mac: 'cc:47:92:00:30:75', serial: '00003075', hardwareRevision: 'V3', imageABI: 'tstk-tvr1-rv32-v1', residentABI: 2, bootloaderABI: 2, minimumReleaseCounter: 1, maximumCodeBytes: 0x11000, maximumDataBytes: 0x1000, maximumBssBytes: 0x3400, signedRAMSupported: true };
describe('selected device survives signed RAM reconnect', () => {
  it('reads and validates the actual bootstrap before binding an automatic load', async () => {
    const query = vi.fn().mockResolvedValue(device);
    const result = await discoverRAMLoadTarget(summary, query);
    expect(query).toHaveBeenCalledTimes(1);
    expect(result.target).toEqual({ mac: device.mac, serial: device.serial });
    expect(Object.isFrozen(result.target)).toBe(true);
    await expect(discoverRAMLoadTarget(summary, async () => ({ ...device, imageABI: 'wrong' }))).rejects.toThrow('qualified');
  });
  it('never replaces a previously selected identity with a different attached stick', async () => {
    const expected = selectedRAMLoadTarget(summary, device);
    await expect(discoverRAMLoadTarget(summary, async () => ({ ...device, mac: 'cc:47:92:00:0f:37', serial: '00000F37' }), expected)).rejects.toThrow('does not match');
    await expect(discoverRAMLoadTarget(summary, async () => { throw new Error('No bootstrap response'); })).rejects.toThrow('No bootstrap');
    const query = vi.fn();
    await expect(discoverRAMLoadTarget({ ...summary, packageKind: undefined }, query)).rejects.toThrow('signed');
    expect(query).not.toHaveBeenCalled();
  });
  it('requires qualified, matching bootstrap metadata and freezes only MAC/serial', () => {
    const target = selectedRAMLoadTarget(summary, device)!;
    expect(target).toEqual({ mac: device.mac, serial: device.serial }); expect(Object.isFrozen(target)).toBe(true);
    expect(() => selectedRAMLoadTarget(summary)).toThrow('intended Time Stick');
    for (const change of [{ signedRAMSupported: false }, { hardwareRevision: 'other' }, { imageABI: 'other' }]) expect(() => selectedRAMLoadTarget(summary, { ...device, ...change })).toThrow('qualified');
  });
  it('calls only the target-bound method, refusing old bridges and unselected devices', async () => {
    const old = vi.fn(), bound = vi.fn().mockResolvedValue({ activationAcknowledged: true, bootVerified: false });
    const native = { ramFirmwareLoad: old, ramFirmwareLoadForDevice: bound } as unknown as NativeTimeStick;
    const target = selectedRAMLoadTarget(summary, device);
    await loadRAMForSelectedDevice(native, 17, 'signed bytes', summary, target);
    expect(bound).toHaveBeenCalledWith(17, 'signed bytes', target); expect(old).not.toHaveBeenCalled();
    await expect(loadRAMForSelectedDevice({ ramFirmwareLoad: old } as unknown as NativeTimeStick, 17, 'signed bytes', summary, target)).rejects.toThrow('Update Time Card Studio');
    await expect(loadRAMForSelectedDevice(native, 17, 'signed bytes', summary)).rejects.toThrow('identity');
    expect(bound).toHaveBeenCalledTimes(1);
  });
  it('preserves pinned compatibility and rejects malformed target identities', async () => {
    const pinned = { ...summary, packageKind: undefined, mac: device.mac }, old = vi.fn().mockResolvedValue({}), bound = vi.fn();
    expect(selectedRAMLoadTarget(pinned)).toBeUndefined();
    await loadRAMForSelectedDevice({ ramFirmwareLoad: old, ramFirmwareLoadForDevice: bound } as unknown as NativeTimeStick, 3, 'pinned bytes', pinned);
    expect(old).toHaveBeenCalledWith(3, 'pinned bytes'); expect(bound).not.toHaveBeenCalled();
    for (const target of [null, { mac: '00:00:00:00:00:00', serial: 'A' }, { mac: '01:00:00:00:00:01', serial: 'A' }, { mac: device.mac, serial: 'A\n' }, { mac: device.mac, serial: 'A', extra: 1 }]) expect(() => requireRAMLoadTarget(target)).toThrow();
  });
});
