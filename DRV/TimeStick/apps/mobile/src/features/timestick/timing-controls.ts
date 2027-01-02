import type { NativeTimeStick } from './native';

/** Re-read capabilities after connecting or installing firmware. Queries never start a run. */
export async function readTimingControls(native: NativeTimeStick) {
  if (!native.midiCommand || !native.midiStatus) throw new Error('Timing controls are unavailable.');
  await native.midiCommand(1);
  let status = await native.midiStatus();
  if (!status.control?.armed && native.midiRate) status = await native.midiRate(0);
  if (!status.control?.armed && native.midiDomain) status = await native.midiDomain(256);
  if (!status.control?.armed && native.midiConfigureServo) status = await native.midiConfigureServo({});
  if (!status.control?.armed && native.ethernetAdapters && native.midiFirmwareInfo) {
    await native.midiFirmwareInfo(); status = await native.midiStatus();
  }
  return status;
}
