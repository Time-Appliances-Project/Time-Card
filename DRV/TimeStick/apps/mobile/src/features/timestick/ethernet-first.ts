import type { NativeTimeStick, NCMTimingOptions } from './native';

export type EthernetFirstTarget = NCMTimingOptions & { serial: string };
type MIDISource = { id: number; name: string; serial?: string };
type BootTransport = Required<Pick<NativeTimeStick, 'ethernetFirstReset' | 'midiSources' | 'midiConnect' |
  'midiDisconnect' | 'midiSelectBootTiming' | 'midiFirmwareInfo'>>;

export function ethernetFirstTransport(native: NativeTimeStick | null): (NativeTimeStick & BootTransport) | null {
  if (!native?.ethernetFirstReset || !native.midiSources || !native.midiConnect ||
      !native.midiDisconnect || !native.midiSelectBootTiming || !native.midiFirmwareInfo) return null;
  return native as NativeTimeStick & BootTransport;
}

export async function switchEthernetFirstTiming(options: {
  transport: BootTransport; target: EthernetFirstTarget; active: () => boolean;
  onTimingSelected?: () => Promise<void>;
  wait?: (ms: number) => Promise<void>; now?: () => number;
}): Promise<number> {
  const { transport, target } = options;
  const wait = options.wait ?? (ms => new Promise(resolve => setTimeout(resolve, ms)));
  const now = options.now ?? (() => performance.now());
  const requireActive = () => {
    if (!options.active()) throw new Error('Timing connection cancelled.');
  };
  const source = async (reconnecting = false): Promise<MIDISource | undefined> => {
    // USB may disappear while the OS is enumerating the returning endpoint.
    // Only discovery is retryable. Never repeat a reset or Timing selection.
    let devices: MIDISource[];
    try { devices = await transport.midiSources(); }
    catch (error) {
      if (!reconnecting) throw error;
      return undefined;
    }
    const matching = devices.filter(device => device.serial === target.serial);
    if (matching.length > 1) throw new Error('Multiple MIDI devices report the selected Time Stick serial.');
    return matching[0];
  };
  requireActive();
  if (await source()) throw new Error('This Time Stick already appears in MIDI. Use Connect Time Stick.');
  requireActive();
  await transport.ethernetFirstReset(target);
  const deadline = now() + 15000;
  let selected = false;
  while (now() < deadline) {
    requireActive();
    const device = await source();
    requireActive();
    if (!device) { await wait(35); continue; }
    try {
      await transport.midiConnect(device.id);
    } catch {
      await transport.midiDisconnect().catch(() => undefined);
      requireActive();
      await wait(35);
      continue;
    }
    try {
      requireActive();
      await transport.midiSelectBootTiming(target.deviceMAC, target.serial);
      await options.onTimingSelected?.();
      selected = true;
    } finally { await transport.midiDisconnect().catch(() => undefined); }
    break;
  }
  if (!selected) throw new Error('Time Stick did not appear during startup. Check its USB connection.');
  // The selector and signed application can enumerate separately. Allow
  // recovery verification, MIDI driver setup and the first live identity read.
  const timingDeadline = now() + 30000;
  while (now() < timingDeadline) {
    requireActive();
    const device = await source(true);
    requireActive();
    if (device) {
      const info = await (async () => {
        try {
          await transport.midiConnect(device.id);
          if (options.active()) return await transport.midiFirmwareInfo();
        } catch {
          // USB re-enumeration can invalidate an endpoint during a read.
        } finally { await transport.midiDisconnect().catch(() => undefined); }
      })();
      requireActive();
      if (info?.status === 'available') {
        if (info.device.mac !== target.deviceMAC || info.device.serial !== target.serial) {
          throw new Error('The timing firmware identifies a different Time Stick.');
        }
        if (info.device.bootState === 'confirmed' && info.device.timingIdle && info.device.cleanupConfirmed) return device.id;
      }
    }
    await wait(150);
  }
  throw new Error('Time Stick acknowledged Timing mode, but the confirmed timing image did not reconnect.');
}
