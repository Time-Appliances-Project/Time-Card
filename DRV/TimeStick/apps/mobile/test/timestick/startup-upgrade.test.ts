import { describe, expect, it, vi } from 'vitest';
import type { NativeTimeStick } from '../../src/features/timestick/native';
import { ethernetRecovery, originalRecovery, startupTiming, startupCompanion, startupSession, readStartup,
  matchesStartup, type StartupRecord } from '../../src/features/timestick/startup-upgrade';
import { updatePacket } from '../../../../packages/timestick-client/update-wire';
import { device, transferId } from './firmware-fixture';

const image = '36c31cbe98223cfe495a80d1aa0e7c8b8b4b435b24f27af8be79958ef30380ce';
const id = { attempt: transferId.replaceAll('-', ''), serial: '000032DB', mac: 'cc:47:92:00:32:db' };
function fixture() {
  let d = device({ ...id, hardwareRevision: 'V3', imageABI: 'tstk-rv32-app-v2', confirmedImageSHA256: image, imageSHA256: image,
    releaseCounter: 72, confirmedReleaseCounter: 72, recoveryImageSHA256: originalRecovery });
  let ethernet = false;
  const records: StartupRecord[] = [];
  const calls: number[] = [];
  const receipt = { ...id, state: 'awaiting-reconnect', flashVerified: true, backupSaved: true, companionSHA256: startupCompanion };
  const port = {
    midiSources: vi.fn(async () => ethernet ? [] : [{ id: 24, name: 'Time Stick', serial: id.serial }]),
    midiConnect: vi.fn(async () => {}), midiDisconnect: vi.fn(async () => {}),
    midiFirmwareInfo: vi.fn(async () => ({ status: 'available', device: d })),
    firmwareTransferID: async () => transferId,
    ethernetFirstTargets: async () => ethernet ? [{ ...id, deviceMAC: id.mac, interfaceName: 'usb0', localIPv4: '169.254.1.2' }] : [],
    ethernetFirstReset: vi.fn(async () => { ethernet = false; }),
    midiSelectBootTiming: vi.fn(async () => {}),
    startupSetup: vi.fn(async (_s: string, _m: string, action: string) => action === 'check' ? { ...receipt, state: 'startup-ready' } : receipt),
    factorySetupStatus: vi.fn(async () => receipt),
    prepareSignedFirmwareUpdate: async () => ({...id, token: 'valid', recoveryImageSHA256: d.recoveryImageSHA256, packageSHA256: startupTiming}),
    signedFirmwareExchange: vi.fn(async (_token: string, op: number) => {
      updatePacket(false, op, 1, transferId, new Uint8Array());
      calls.push(op);
      const r = Buffer.alloc(172);
      r[2] = op === 0x19 ? 5 : 3;
      r.writeUInt32LE(72,16);
      r.set(Buffer.from(id.mac.replaceAll(':',''), 'hex'),20);
      r.set(Buffer.from(id.serial),26);
      r.set(Buffer.from(image,'hex'),90);
      return r.toString('base64');
    }),
  };
  const session = startupSession(port as unknown as NativeTimeStick, id, 'verified', () => true, async r => { records.push(readStartup(JSON.stringify(r))!); }, () => {});
  return { port, records, session, calls, receipt, initial: d,
    boot: (chain: string, rescue: boolean, network = false) => {
      ethernet = network;
      d = { ...d, recoveryImageSHA256: chain, imageSHA256: rescue ? chain : image, bootState: rescue ? 'rescue' : 'confirmed' };
    } };
}

describe('Desktop Ethernet startup upgrade', () => {
  it('requires verified recovery, matching readback, a real Ethernet observation and return to confirmed MIDI', async () => {
    const f = fixture();
    await f.session.enter();
    f.boot(originalRecovery, true);
    await f.session.install();
    expect(f.records.at(-1)?.stage).toBe('written');
    await expect(f.session.resume(false)).rejects.toThrow();
    f.boot(ethernetRecovery, true);
    await f.session.resume(false);
    await expect(f.session.verify()).rejects.toThrow('Ethernet');
    expect(f.port.ethernetFirstReset).not.toHaveBeenCalled();
    f.boot(ethernetRecovery, false, true);
    await f.session.verify();
    expect(f.calls).toEqual([0x18, 0x19, 0x1a]);
    expect(f.port.ethernetFirstReset).toHaveBeenCalledOnce();
    expect(f.port.midiSelectBootTiming).toHaveBeenCalledWith(id.mac, id.serial);
    expect(f.records.map(r => r.stage)).toEqual(['entering','writing','written','resuming','ethernet','switching','complete']);
  });
  it('refuses changed devices and trial images before handing off USB', async () => {
    const f = fixture();
    for (const delta of [{mac: 'cc:47:92:00:12:34'}, {confirmedReleaseCounter:71}, {timingIdle:false},
      {bootState:'trial' as const}, {recoveryImageSHA256: ethernetRecovery}, {confirmedImageSHA256:'0'.repeat(64)}])
      expect(matchesStartup({ ...f.initial, ...delta },id,originalRecovery)).toBe(false);
    f.port.midiSources.mockResolvedValueOnce([{ id: 1, serial: '00000FC8', name: 'Other' }]);
    await expect(f.session.install()).rejects.toThrow('matching');
    expect(f.port.startupSetup).not.toHaveBeenCalled();
  });
  it('rejects an unrelated helper receipt and never resubmits writes to recover it', async () => {
    const f = fixture();
    f.boot(originalRecovery, true);
    f.receipt.mac = 'cc:47:92:00:12:34';
    await expect(f.session.install()).rejects.toThrow('receipt');
    await expect(f.session.recoverReceipt()).rejects.toThrow('receipt');
    expect(f.port.startupSetup).toHaveBeenCalledOnce();
    expect(f.records.map(r => r.stage)).toEqual(['writing']);
    expect(() => readStartup('{"stage":"written"}')).toThrow();
  });
  it('recovers only the matching saved readback after an app restart', async () => {
    const f = fixture();
    f.port.factorySetupStatus.mockResolvedValue({ ...f.receipt, attempt: '0'.repeat(32) });
    await f.session.recoverReceipt();
    expect(f.port.startupSetup).toHaveBeenCalledWith(id.serial, id.mac, 'receipt', id.attempt);
    expect(f.records.at(-1)?.stage).toBe('written');
    f.receipt.attempt = 'a'.repeat(32);
    await expect(f.session.recoverReceipt()).rejects.toThrow('receipt');
    expect(f.calls).toEqual([]);
  });
  it('never records a successful selector handoff when MIDI selection was not acknowledged', async () => {
    const f = fixture();
    f.boot(ethernetRecovery, false, true);
    f.port.midiSelectBootTiming.mockRejectedValueOnce(new Error('No acknowledgement'));
    await expect(f.session.verify()).rejects.toThrow('No acknowledgement');
    expect(f.port.ethernetFirstReset).toHaveBeenCalledOnce();
    expect(f.records).toHaveLength(0);
  });
  it('allows a return to original timing before programming and rejects stale recovery after switching', async () => {
    const f = fixture();
    f.boot(originalRecovery, true);
    await f.session.resume(true);
    expect(f.calls).toEqual([0x1a]);
    expect(() => updatePacket(false, 0x1a, 1, transferId, Uint8Array.of(1))).toThrow();
    expect(() => updatePacket(false, 0x1a, 1, '00000000-0000-0000-0000-000000000000', new Uint8Array())).toThrow();
    expect(f.port.startupSetup).not.toHaveBeenCalled();
    f.boot(originalRecovery,false,true);
    await expect(f.session.verify()).rejects.toThrow('recovery');
    expect(f.records.at(-1)?.stage).toBe('switching');
  });
});
