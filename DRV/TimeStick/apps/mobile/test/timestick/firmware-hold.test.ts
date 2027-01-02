import { expect, it, vi } from 'vitest';
import { firmwareWireTransport } from '../../src/features/timestick/firmware-wire';
import { firmwareBase64 } from '../../src/features/timestick/firmware-catalog';
import type { FirmwareDevice } from '../../src/features/timestick/firmware-update';

const device = { serial:'00000F37', mac:'cc:47:92:00:0f:37', bootState:'rescue',
  recoveryBootHold:true, timingIdle:true, cleanupConfirmed:true } as FirmwareDevice;
const transfer='00112233-4455-4677-8899-aabbccddeeff';
function reply() {
  const b=new Uint8Array(172);b.set([0xcc,0x47,0x92,0,0x0f,0x37],20);
  b.set(new TextEncoder().encode(device.serial),26);return b;
}
it('sends only an empty hold command and checks the physical identity in its acknowledgment', async()=>{
  const exchange=vi.fn(async()=>firmwareBase64(reply()));
  await firmwareWireTransport(exchange,device).holdRecovery(1,transfer);
  expect(exchange.mock.calls).toEqual([[0x19,1,transfer,'']]);
  const wrong=reply();wrong[25]^=1;
  await expect(firmwareWireTransport(async()=>firmwareBase64(wrong),device).holdRecovery(1,transfer)).rejects.toThrow('another device');
});
it('blocks hold outside idle resident recovery and never retries a lost acknowledgment', async()=>{
  const exchange=vi.fn(async()=>{throw new Error('Lost acknowledgment');});
  for(const change of [{recoveryBootHold:false},{bootState:'confirmed'},{bootState:'trial'},{timingIdle:false},{cleanupConfirmed:false}]) {
    await expect(firmwareWireTransport(exchange,{...device,...change} as FirmwareDevice).holdRecovery(1,transfer)).rejects.toThrow('cannot be held');
  }
  expect(exchange).not.toHaveBeenCalled();
  await expect(firmwareWireTransport(exchange,device).holdRecovery(1,transfer)).rejects.toThrow('Lost acknowledgment');
  expect(exchange).toHaveBeenCalledTimes(1);
});

it('allows signed recovery hold only for the exact authorized updater and device', async () => {
  const target = {serial: device.serial, mac: device.mac, recoveryImageSHA256: '1'.repeat(64)};
  const recovery = {...device, ...target, recoveryBootHold: false, recoveryIdentityScope: 'resident-chain-v1'} as FirmwareDevice;
  const exchange = vi.fn(async () => firmwareBase64(reply()));
  await firmwareWireTransport(exchange, recovery, target).holdRecovery(1, transfer);
  for (const wrong of [{serial: 'OTHER'}, {mac: 'cc:47:92:00:00:01'}, {recoveryImageSHA256: '2'.repeat(64)}]) {
    await expect(firmwareWireTransport(exchange, recovery, {...target, ...wrong}).holdRecovery(1, transfer)).rejects.toThrow('cannot be held');
  }
  expect(exchange.mock.calls).toEqual([[0x19, 1, transfer, '']]);
});

it('resumes only verified recovery, validates restart and never retries an uncertain command', async()=>{
  const ready={...device,recoveryIdentityScope:'resident-chain-v1',protectedRecovery:true} as FirmwareDevice;
  const ack=reply();ack[2]=3;
  const exchange=vi.fn(async()=>firmwareBase64(ack));
  await firmwareWireTransport(exchange,ready).resumeConfirmed(1,transfer);
  expect(exchange.mock.calls).toEqual([[0x1a,1,transfer,'']]);
  for(const change of [{bootState:'confirmed'},{protectedRecovery:false},{timingIdle:false},{cleanupConfirmed:false},{recoveryIdentityScope:'factory-only-v1'}]) {
    await expect(firmwareWireTransport(exchange,{...ready,...change} as FirmwareDevice).resumeConfirmed(1,transfer)).rejects.toThrow('cannot restart');
  }
  expect(exchange).toHaveBeenCalledTimes(1);
  await expect(firmwareWireTransport(async()=>firmwareBase64(reply()),ready).resumeConfirmed(1,transfer)).rejects.toThrow('did not acknowledge');
  const wrong=reply();wrong[2]=3;wrong[25]^=1;
  await expect(firmwareWireTransport(async()=>firmwareBase64(wrong),ready).resumeConfirmed(1,transfer)).rejects.toThrow('another device');
  const lost=vi.fn(async()=>{throw new Error('Lost acknowledgment');});
  await expect(firmwareWireTransport(lost,ready).resumeConfirmed(1,transfer)).rejects.toThrow('Lost acknowledgment');
  expect(lost).toHaveBeenCalledTimes(1);
});
