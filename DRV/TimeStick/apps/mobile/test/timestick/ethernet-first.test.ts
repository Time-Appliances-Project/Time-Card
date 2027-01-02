import { describe, expect, it, vi } from 'vitest';
import { switchEthernetFirstTiming } from '../../src/features/timestick/ethernet-first';
import { device } from './firmware-fixture';

const identity = device();
const target = { serial: identity.serial, deviceMAC: identity.mac, interfaceName: 'usb0', localIPv4: '169.254.100.2' };
const source = { id: 21, serial: target.serial, name: 'Time Stick recovery' };

function fixture() {
  let elapsed = 0;
  const transport = {
    ethernetFirstReset: vi.fn(async () => {}),
    midiSources: vi.fn<() => Promise<Array<typeof source>>>().mockResolvedValueOnce([]).mockResolvedValue([source]),
    midiConnect: vi.fn(async () => {}),
    midiDisconnect: vi.fn(async () => {}),
    midiSelectBootTiming: vi.fn(async () => {}),
    midiFirmwareInfo: vi.fn(async () => ({ status: 'available' as const, device: identity })),
  };
  return { target, transport, active: () => true, now: () => elapsed,
    wait: async (ms: number) => { elapsed += ms; } };
}

describe('Ethernet-first Timing handoff', () => {
  it('resets once and waits for the same confirmed stick after MIDI re-enumerates', async () => {
    const options = fixture();
    options.transport.midiSources.mockReset().mockResolvedValueOnce([{ ...source, serial: 'OTHER' }])
      .mockResolvedValueOnce([source]).mockResolvedValue([{ ...source, id: 22 }]);
    options.transport.midiFirmwareInfo.mockRejectedValueOnce(new Error('USB endpoint went away'));
    await expect(switchEthernetFirstTiming(options)).resolves.toBe(22);
    expect(options.transport.ethernetFirstReset).toHaveBeenCalledExactlyOnceWith(target);
    expect(options.transport.midiSelectBootTiming).toHaveBeenCalledExactlyOnceWith(target.deviceMAC, target.serial);
  });

  it('survives a delayed driver return with a reused endpoint number and verifies the application', async () => {
    const options = fixture();
    options.transport.midiSources.mockReset().mockResolvedValueOnce([]).mockResolvedValueOnce([source])
      .mockRejectedValueOnce(new Error('USB interface removed'))
      .mockImplementation(async () => options.now() < 18500 ? [] : [source]);
    options.transport.midiFirmwareInfo.mockResolvedValueOnce({ status: 'available', device: device({ bootState: 'rescue' }) });
    await expect(switchEthernetFirstTiming(options)).resolves.toBe(source.id);
    expect(options.transport.midiFirmwareInfo).toHaveBeenCalledTimes(2);
    expect(options.transport.ethernetFirstReset).toHaveBeenCalledTimes(1);
    expect(options.transport.midiSelectBootTiming).toHaveBeenCalledTimes(1);
  });

  it('stops waiting for a missing device without issuing another selection', async () => {
    const options = fixture();
    options.transport.midiSources.mockReset().mockResolvedValueOnce([]).mockResolvedValueOnce([source])
      .mockResolvedValue([]);
    await expect(switchEthernetFirstTiming(options)).rejects.toThrow('did not reconnect');
    expect(options.now()).toBe(30000);
    expect(options.transport.midiSelectBootTiming).toHaveBeenCalledTimes(1);
  });

  it('still refuses duplicate serials during re-enumeration', async () => {
    const options = fixture();
    options.transport.midiSources.mockReset().mockResolvedValueOnce([]).mockResolvedValueOnce([source])
      .mockResolvedValue([source, { ...source, id: 23 }]);
    await expect(switchEthernetFirstTiming(options)).rejects.toThrow('Multiple MIDI devices');
    expect(options.transport.midiFirmwareInfo).not.toHaveBeenCalled();
  });

  it('leaves an already enumerated MIDI stick alone', async () => {
    const options = fixture();
    options.transport.midiSources.mockReset().mockResolvedValue([source]);
    await expect(switchEthernetFirstTiming(options)).rejects.toThrow('already appears in MIDI');
    expect(options.transport.ethernetFirstReset).not.toHaveBeenCalled();
  });

  it('rejects a different firmware identity after the handoff', async () => {
    const options = fixture();
    options.transport.midiFirmwareInfo.mockResolvedValue({ status: 'available', device: device({ mac: '02:00:00:00:00:02' }) });
    await expect(switchEthernetFirstTiming(options)).rejects.toThrow('identifies a different Time Stick');
  });

  it('never retries a Timing selection when the acknowledgment was lost', async () => {
    const options = fixture();
    options.transport.midiSelectBootTiming.mockRejectedValue(new Error('Acknowledgment lost'));
    await expect(switchEthernetFirstTiming(options)).rejects.toThrow('Acknowledgment lost');
    expect(options.transport.midiSelectBootTiming).toHaveBeenCalledTimes(1);
    expect(options.transport.midiDisconnect).toHaveBeenCalledTimes(1);
  });
});
