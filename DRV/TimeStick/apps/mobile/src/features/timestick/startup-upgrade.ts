import type { FirmwareDevice } from './firmware-update';
import type { NativeTimeStick } from './native';
import type { FactorySetupProgress } from './factory-setup';
import { firmwareWireTransport } from './firmware-wire';
import { ethernetFirstTransport, switchEthernetFirstTiming } from './ethernet-first';

export const startupTiming = 'bde93def7272fb5835b8e7b80901c1af37d8db00aa71a8e38a8150471409caf1';
export const startupCompanion = 'c67fcbba24625daead2620454c69921d1ee79af6e887847a440a0fc0a9ddccbd';
export const ethernetRecovery = '7890ea8c56e0d8aa859edae74699490a89e3434646f72a87028fa8c5ec024fff';
const timing = '36c31cbe98223cfe495a80d1aa0e7c8b8b4b435b24f27af8be79958ef30380ce';
export const originalRecovery = '11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7';
type Identity = Pick<FirmwareDevice, 'serial' | 'mac'>;
const stages = ['entering', 'writing', 'written', 'resuming', 'ethernet', 'switching', 'complete', 'cancelled'] as const;
export type StartupStage = typeof stages[number];
export type StartupRecord = Identity & { attempt: string; stage: StartupStage; companion: string };
type Receipt = FactorySetupProgress & { attempt?: string; companionSHA256?: string; mac?: string };

const validAttempt = (s: string) => typeof s === 'string' && /^[a-f0-9]{32}$/.test(s);
const valid = (d: Identity) => /^[0-9a-f]{8}$/i.test(d.serial) && /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(d.mac);
export function readStartup(text: string | null): StartupRecord | null {
  if (!text) return null;
  const r = JSON.parse(text);
  if (!r || !valid(r) || !validAttempt(r.attempt) || !stages.includes(r.stage) || r.companion !== startupCompanion)
    throw new Error('The saved Ethernet startup record is invalid. Check the device before proceeding.');
  return r;
}
export const ethernetBaseline = (d: FirmwareDevice) => d.recoveryIdentityScope === 'resident-chain-v1' &&
  d.recoveryImageSHA256 === ethernetRecovery && (d.confirmedReleaseCounter > 72 ||
    (d.confirmedReleaseCounter === 72 && d.confirmedImageSHA256 === timing));

export function matchesStartup(d: FirmwareDevice, target: Identity, recovery: string, rescue = false) {
  return valid(target) && d.serial === target.serial && d.mac === target.mac &&
    d.chip === 'AX88279A' && d.model === 'TimeStick3' && d.hardwareRevision === 'V3' &&
    d.imageABI === 'tstk-rv32-app-v2' && d.recoveryProtocol === 'tstk-ab-v1' &&
    d.recoveryImageSHA256 === recovery && d.recoveryIdentityScope === 'resident-chain-v1' &&
    d.confirmedReleaseCounter === 72 && d.confirmedImageSHA256 === timing && d.timingIdle && d.cleanupConfirmed &&
    (rescue ? d.bootState === 'rescue' && d.imageSHA256 === recovery && d.protectedRecovery :
      d.bootState === 'confirmed' && d.releaseCounter === 72 && d.imageSHA256 === timing && d.recoveryEntry);
}

// Each restart is explicit. A missing USB receipt is never permission to repeat a command.
export function startupSession(native: NativeTimeStick, target: Identity & { attempt: string }, authBytes: string,
  active: () => boolean, save: (r: StartupRecord) => Promise<void>, progress: (s: string) => void) {
  const port = ethernetFirstTransport(native);
  if (!valid(target) || !validAttempt(target.attempt) || !port || !native.startupSetup || !native.factorySetupStatus || !native.ethernetFirstTargets ||
      !native.prepareSignedFirmwareUpdate || !native.signedFirmwareExchange || !native.firmwareTransferID)
    throw new Error('Ethernet startup installation is unavailable on this platform.');
  const { mac, serial, attempt } = target;
  const persist = (stage: StartupStage) => save({ serial, mac, stage, attempt, companion: startupCompanion });
  const check = () => { if (!active()) throw new Error('Startup paused. Check the saved step before continuing.'); };
  async function inspected(recovery: string, rescue: boolean) {
    check();
    const info = await port!.midiFirmwareInfo();
    if (info.status !== 'available' || !matchesStartup(info.device, target, recovery, rescue))
      throw new Error('Check the serial, confirmed 80.4 image and recovery firmware. Stop PTP and GNSS first.');
    return info.device;
  }
  async function connect() {
    check();
    await port!.midiDisconnect();
    const matches = (await port!.midiSources()).filter(s => s.serial === serial);
    if (matches.length !== 1) throw new Error('Connect only the matching MIDI device for ' + serial + ' and check again.');
    check();
    await port!.midiConnect(matches[0].id);
  }
  async function command(d: FirmwareDevice, op: 'enterRecovery' | 'holdRecovery' | 'resumeConfirmed') {
    const transfer = await native.firmwareTransferID!();
    const a = await native.prepareSignedFirmwareUpdate!(serial, mac, transfer, authBytes);
    if (a.serial !== serial || a.mac !== mac || a.packageSHA256 !== startupTiming || a.recoveryImageSHA256 !== d.recoveryImageSHA256)
      throw new Error('Startup authorization changed.');
    const wire = firmwareWireTransport((...args) => native.signedFirmwareExchange!(a.token, ...args), d, a);
    check();
    const reply = await wire[op](1, transfer);
    if (reply.confirmedImageSHA256 !== timing || reply.confirmedReleaseCounter !== 72)
      throw new Error('The confirmed timing image changed during startup setup.');
  }
  async function receipt(initial: Receipt, preflight: boolean) {
    let r = initial;
    while (r.busy) {
      check();
      progress(r.message);
      await new Promise(resolve => setTimeout(resolve, 350));
      r = await native.factorySetupStatus!();
    }
    if (r.state === 'stopped') throw new Error(r.message);
    if (r.attempt !== attempt || r.serial !== serial || r.mac !== mac || r.companionSHA256 !== startupCompanion ||
        (preflight ? r.state !== 'startup-ready' : r.state !== 'awaiting-reconnect' || !r.flashVerified || !r.backupSaved))
      throw new Error('No matching USB readback receipt. Inspect the installer report before continuing.');
  }
  return {
    async enter() {
      await inspected(originalRecovery, false);
      await receipt(await native.startupSetup!(serial, mac, 'check', attempt), true);
      const current = await inspected(originalRecovery, false);
      await persist('entering');
      await command(current, 'enterRecovery');
      await port.midiDisconnect();
    },
    async install() {
      await connect();
      await command(await inspected(originalRecovery, true), 'holdRecovery');
      await port.midiDisconnect();
      await persist('writing');
      check();
      await receipt(await native.startupSetup!(serial, mac, 'install', attempt), false);
      await persist('written');
    },
    async recoverReceipt() {
      const status = await native.factorySetupStatus!() as Receipt;
      const result = status.busy || status.attempt === attempt
        ? status : await native.startupSetup!(serial, mac, 'receipt', attempt);
      await receipt(result, false);
      await persist('written');
    },
    async resume(cancel: boolean) {
      await connect();
      const current = await inspected(cancel ? originalRecovery : ethernetRecovery, true);
      if (!cancel) await persist('resuming');
      await command(current, 'resumeConfirmed');
      await port.midiDisconnect();
      await persist(cancel ? 'cancelled' : 'ethernet');
    },
    async checkRunning(cancel: boolean) {
      await connect();
      const result = await inspected(cancel ? originalRecovery : ethernetRecovery, false);
      await port.midiDisconnect();
      await persist(cancel ? 'cancelled' : 'ethernet');
      return result;
    },
    async verify(fromMidi = false) {
      check();
      if (fromMidi) {
        await connect();
      } else {
        await port.midiDisconnect();
        const found = (await native.ethernetFirstTargets!()).filter(t => t.serial === serial && t.deviceMAC === mac);
        if (found.length !== 1) throw new Error('Waiting for the matching USB Ethernet interface. Check its link-local IPv4 address.');
        // Allow a MIDI-only follow-up check only after the selector acknowledged the request.
        const id = await switchEthernetFirstTiming({ transport: port, target: found[0], active,
          onTimingSelected: () => persist('switching') });
        check();
        await port.midiConnect(id);
      }
      const result = await inspected(ethernetRecovery, false);
      await persist('complete');
      return result;
    },
  };
}
