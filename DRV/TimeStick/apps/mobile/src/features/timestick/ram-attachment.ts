type Source = { id: number; name: string };
type Options = {
  sources: () => Promise<Source[]>;
  cancelled: () => boolean;
  now?: () => number;
  wait?: (milliseconds: number) => Promise<void>;
  acceptExisting?: boolean;
  timeoutMilliseconds?: number;
  timeoutMessage?: string;
  /** Read-only discovery until one device acknowledges the bootstrap handoff. */
  requestBootstrap?: () => Promise<boolean>;
};

/** One explicit loading request, with enumeration only and no automatic write retries. */
export async function waitForRAMBootstrap(options: Options): Promise<number> {
  const now = options.now ?? (() => performance.now());
  const wait = options.wait ?? (ms => new Promise(resolve => setTimeout(resolve, ms)));
  const started = now();
  let handoffStarted: number | undefined, nextDiscovery = started;
  const timeout = options.timeoutMilliseconds ?? 120_000;
  if (!Number.isFinite(timeout) || timeout <= 0 || timeout > 300_000) throw new Error('Invalid Time Stick wait duration.');
  const active = () => {
    if (options.cancelled()) throw new Error('Waiting for Time Stick was cancelled.');
    const elapsed = now() - started;
    if (!Number.isFinite(elapsed) || elapsed < 0 || elapsed >= timeout)
      throw new Error(options.timeoutMessage ?? 'No new Time Stick connection arrived. Choose Load timing firmware to try again.');
    if (handoffStarted !== undefined && now() - handoffStarted >= 15_000)
      throw new Error('Time Stick acknowledged the switch, but its firmware loader did not appear. No firmware was transferred. Unplug it for 15 seconds, choose Load timing firmware, then reconnect it with Time Card Studio open. If it returns only as an Ethernet adapter, initial device setup is required; reconnecting alone cannot install the missing loader.');
  };
  const read = async () => {
    active();
    const sources = await options.sources();
    active();
    return sources.filter(source => /^(AX88279A|Time\s*Stick)(?:\b|$)/i.test(source.name));
  };
  const first = await read();
  if (options.acceptExisting && first.length) {
    if (first.length !== 1) throw new Error('More than one Time Stick MIDI device is connected. Keep only the intended stick connected before loading.');
    return first[0].id;
  }
  const initial = new Set(first.map(source => source.id));
  const absent = new Set<number>();
  for (;;) {
    await wait(200);
    const current = await read(), ids = new Set(current.map(source => source.id));
    for (const id of initial) if (!ids.has(id)) absent.add(id);
    const fresh = current.filter(source => !initial.has(source.id) || absent.has(source.id));
    if (!fresh.length) {
      if (!current.length && options.requestBootstrap && handoffStarted === undefined && now() >= nextDiscovery) {
        const acknowledged = await options.requestBootstrap(); active();
        if (acknowledged) handoffStarted = now();
        nextDiscovery = now() + 1000;
      }
      continue;
    }
    if (current.length !== 1)
      throw new Error('More than one Time Stick MIDI device is connected. Keep only the intended stick connected before loading.');
    return fresh[0].id;
  }
}
