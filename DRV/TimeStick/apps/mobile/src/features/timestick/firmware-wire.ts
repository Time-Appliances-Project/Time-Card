import { firmwareBase64, decodeFirmwareBase64 } from './firmware-catalog';
import { firmwareIdentifier } from './firmware-package';
import type { FirmwareDevice, FirmwareUpdateCommand, FirmwareUpdateReceipt, FirmwareResumeStatus } from './firmware-update';
import type { FirmwareRecoveryTarget, NativeTimeStick } from './native';

type Exchange = NonNullable<NativeTimeStick['midiFirmwareExchange']>;
const opcodes = { begin: 0x12, write: 0x13, verify: 0x14, activate: 0x15, confirm: 0x16, abort: 0x17 } as const;
const phases = ['none', 'receiving', 'verified', 'rebooting', 'trial', 'confirmed', 'aborted'] as const;
const little = (value: number, count = 4) => Uint8Array.from({ length: count }, (_, i) => (value >>> (8 * i)) & 255);
const join = (...items: Uint8Array[]) => { const out = new Uint8Array(items.reduce((n, b) => n + b.length, 0)); let p = 0; for (const b of items) { out.set(b, p); p += b.length; } return out; };
const hex = (bytes: Uint8Array) => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
function statusBody(encoded: string, device: Pick<FirmwareDevice, 'serial' | 'mac'>) {
  const b = decodeFirmwareBase64(encoded, 384);
  if (b.length !== 172) throw new Error('Invalid firmware status size.');
  const view = new DataView(b.buffer, b.byteOffset, b.byteLength), code = view.getUint16(0, true);
  if (code !== 0) throw new Error(`Device rejected firmware operation (status ${code}).`);
  const raw = b.slice(26, 58), end = raw.indexOf(0), size = end < 0 ? raw.length : end;
  if (!size || raw.slice(size).some(n => n !== 0) || raw.slice(0, size).some(n => !((n >= 48 && n <= 57) || (n >= 65 && n <= 90) || (n >= 97 && n <= 122) || [45, 46, 95].includes(n)))) throw new Error('Invalid firmware device identity.');
  const serial = String.fromCharCode(...raw.slice(0, size));
  const mac = Array.from(b.slice(20, 26), n => n.toString(16).padStart(2, '0')).join(':');
  if (serial !== device.serial || mac !== device.mac || b[3] !== 0 || b[2] >= phases.length) throw new Error('Firmware reply belongs to another device or state.');
  const id = hex(b.slice(122, 138)), packageId = `${id.slice(0, 8)}-${id.slice(8, 12)}-${id.slice(12, 16)}-${id.slice(16, 20)}-${id.slice(20)}`;
  return { serial, mac, phase: phases[b[2]], committedBytes: view.getUint32(4, true), lastRequestId: view.getUint32(8, true),
    releaseCounter: view.getUint32(12, true), confirmedReleaseCounter: view.getUint32(16, true),
    payloadSHA256: hex(b.slice(58, 90)), confirmedImageSHA256: hex(b.slice(90, 122)), packageId,
    prefixSHA256: hex(b.slice(138, 170)), authReceived: view.getUint16(170, true) };
}

/** Native code matches opcode, request ID, UUID and physical endpoint.
 * No flash addresses, automatic retries or implicit reboot/confirmation.
 */
export function firmwareWireTransport(exchange: Exchange, device: FirmwareDevice, authorizedRecovery?: FirmwareRecoveryTarget) {
  const send = async (op: number, request: number, transfer: string, body: Uint8Array = new Uint8Array()) => {
    if (!Number.isInteger(request) || request < 1 || request > 0xffffffff || !firmwareIdentifier(transfer)) throw new Error('Invalid update request identity.');
    return statusBody(await exchange(op, request, transfer, firmwareBase64(body)), device);
  };
  return {
    async holdRecovery(request: number, transfer: string) {
      const signedHold = authorizedRecovery?.serial === device.serial && authorizedRecovery.mac === device.mac &&
        authorizedRecovery.recoveryImageSHA256 === device.recoveryImageSHA256 && device.recoveryIdentityScope === 'resident-chain-v1';
      if ((device.recoveryBootHold !== true && !signedHold) || device.bootState !== 'rescue' ||
        !device.timingIdle || !device.cleanupConfirmed) throw new Error('This device cannot be held in recovery.');
      return send(0x19, request, transfer);
    },
    async resumeConfirmed(request: number, transfer: string) {
      if (device.bootState !== 'rescue' || device.recoveryIdentityScope !== 'resident-chain-v1' ||
        !device.protectedRecovery || !device.timingIdle || !device.cleanupConfirmed) {
        throw new Error('This device cannot restart its confirmed firmware from recovery.');
      }
      const status = await send(0x1a, request, transfer);
      if (status.phase !== 'rebooting') throw new Error('The device did not acknowledge restarting its confirmed firmware.');
      return status;
    },
    async enterRecovery(request: number, transfer: string) {
      const status = await send(0x18, request, transfer);
      if (status.phase !== 'rebooting') throw new Error('The device did not acknowledge entering recovery.');
      return status;
    },
    async execute(command: FirmwareUpdateCommand): Promise<FirmwareUpdateReceipt> {
      if (command.serial !== device.serial || command.mac !== device.mac) throw new Error('Update command does not match this device.');
      let body: Uint8Array = new Uint8Array();
      if (command.operation === 'begin') {
        const manifest = command.manifestBytes, signature = command.signature;
        if (!manifest?.length || manifest.length > Math.min(2048, device.maximumManifestBytes) || signature?.length !== 384) throw new Error('Invalid firmware authorization.');
        const auth = join(manifest, signature);
        const reset = await send(0x10, command.requestId, command.transferId, join(little(manifest.length, 2), little(signature.length, 2)));
        if (reset.authReceived !== 0) throw new Error('Authorization upload did not reset.');
        for (let at = 0; at < auth.length; at += 256) {
          const end = Math.min(at + 256, auth.length);
          const ack = await send(0x11, command.requestId, command.transferId, join(little(at, 2), auth.slice(at, end)));
          if (ack.authReceived !== end) throw new Error('Authorization acknowledgment has the wrong byte count.');
        }
      } else if (command.operation === 'write') {
        if (!Number.isInteger(command.offset) || command.offset! < 0 || command.offset! % 256 !== 0 || command.offset! > 98_304 || command.data?.length !== 256 || device.maximumChunkBytes < 256 || command.offset! + command.data.length > Math.min(98_304, device.maximumImageBytes)) throw new Error('Invalid firmware payload chunk.');
        body = join(little(command.offset!), command.data);
      }
      const r = await send(opcodes[command.operation], command.requestId, command.transferId, body);
      const expected = ({ begin: 'receiving', write: 'receiving', verify: 'verified', activate: 'rebooting', confirm: 'confirmed', abort: 'aborted' } as const)[command.operation];
      if (r.phase !== expected || r.lastRequestId !== command.requestId || r.packageId.toLowerCase() !== command.packageId.toLowerCase()) throw new Error('Firmware durable receipt does not match the command.');
      return { operation: command.operation, requestId: command.requestId, transferId: command.transferId,
        serial: r.serial, mac: r.mac, payloadSHA256: r.payloadSHA256, releaseCounter: r.releaseCounter,
        committedBytes: r.committedBytes, phase: expected, confirmedImageSHA256: r.confirmedImageSHA256, confirmedReleaseCounter: r.confirmedReleaseCounter };
    },
    async status(request: number, transfer: string): Promise<FirmwareResumeStatus> {
      const r = await send(2, request, transfer);
      if (r.phase === 'none' || !firmwareIdentifier(r.packageId)) throw new Error('No matching durable firmware transfer.');
      return { transferId: transfer, packageId: r.packageId, payloadSHA256: r.payloadSHA256, releaseCounter: r.releaseCounter,
        phase: r.phase, committedBytes: r.committedBytes, prefixSHA256: r.prefixSHA256, lastRequestId: r.lastRequestId };
    },
  };
}
