type Source = { id: number; name: string };
export async function prepareTimingConnection(options: {
  load: () => Promise<void>; sources: () => Promise<Source[]>; connect: (id: number) => Promise<void>;
  cancelled: () => boolean; wait?: (milliseconds: number) => Promise<void>;
  now?: () => number;
}) {
  const wait = options.wait ?? (ms => new Promise(resolve => setTimeout(resolve, ms)));
  const now = options.now ?? (() => performance.now());
  const active = () => { if (options.cancelled()) throw new Error('Connection cancelled.'); };
  active(); await options.load(); active();
  // USB re-enumeration varies by host and hub. Only enumeration is retried;
  // a load and the eventual connection are each submitted once.
  const started = now();
  await wait(1200);
  for (;;) {
    active();
    const elapsed = now() - started;
    if (!Number.isFinite(elapsed) || elapsed < 0 || elapsed >= 15_000)
      throw new Error('Timing firmware was loaded, but its USB connection has not appeared. Keep Time Stick connected and choose Connect again.');
    const sources = await options.sources(); active();
    const matching = sources.filter(source => /^(AX88279A|Time\s*Stick)(?:\b|$)/i.test(source.name));
    if (matching.length > 1) throw new Error('Timing firmware was loaded. Select the intended Time Stick and connect again.');
    if (matching.length === 1) { await options.connect(matching[0].id); active(); return; }
    await wait(200);
  }
}
