import { uint, integer } from './wire';

export type ClockExchange = { raw: number[]; sent: string; received: string; wallNs: string; wallHost: string };
export type ClockSample = { sent: bigint; received: bigint; midpoint: bigint; device: bigint; run: number; generation: number; addend: number; hostControlled: boolean; uncertainty: number; roundTrip: number };
export class ClockNotReady extends Error {}

export function clockSample(v: ClockExchange): ClockSample {
  const b = Uint8Array.from(v.raw), sent = BigInt(v.sent), received = BigInt(v.received);
  if (b.length !== 64 || b[8] !== 8 || b[9] !== 0 || b[10] !== 2 || b[29] !== 127 || b[31] !== 1 || uint(b, 12) || !(uint(b, 60) & 1) || uint(b, 60) & ~3 || uint(b, 38) >= 1e9 || uint(b, 48) >= 1e9) throw new ClockNotReady('Time Stick clock is not ready. Start PTP or use Device to Time Stick.');
  const rx = integer(b, 32, 6) * 1000000000n + BigInt(uint(b, 38));
  const tx = integer(b, 42, 6) * 1000000000n + BigInt(uint(b, 48));
  const roundTrip = Number(received - sent), processing = Number(tx - rx);
  if (roundTrip <= 0 || roundTrip >= 250e6 || processing < 0 || processing > roundTrip + 1000) throw new Error('Clock exchange was delayed or crossed an adjustment.');
  return { sent, received, midpoint: (sent + received) / 2n, device: (rx + tx) / 2n, run: uint(b, 16), generation: uint(b, 52), addend: uint(b, 56), hostControlled: !!(uint(b, 60) & 2), uncertainty: Math.max(0, roundTrip - processing) / 2 + processing * .001, roundTrip };
}

/** Integer absolute epochs with bounded floating-point relative regression. */
export class ClockFit {
  samples: ClockSample[] = []; host = 0n; device = 0n; rate = 1; residual = Infinity; uncertainty = Infinity; revision = 0; fitted = false;
  reset() { this.samples = []; this.fitted = false; this.rate = 1; this.residual = this.uncertainty = Infinity; this.revision++; }
  time(host: bigint) {
    if (!this.samples.length || Math.abs(Number(host - this.host)) > 60e9) throw new Error('Clock correlation expired.');
    return this.device + BigInt(Math.round(Number(host - this.host) * this.rate));
  }
  hostTime(device: bigint) { return this.host + BigInt(Math.round(Number(device - this.device) / this.rate)); }
  estimated(now: bigint) { const last = this.samples.at(-1); return this.uncertainty + (last ? Math.max(0, Number(now - last.received)) * .0002 : Infinity); }
  locked(now: bigint) { const last = this.samples.at(-1); return !!last && now >= last.received && now - last.received < 1000000000n && this.fitted && this.residual < 1e6 && this.estimated(now) <= 5e6; }
  add(v: ClockSample) {
    const last = this.samples.at(-1);
    if (last && v.sent <= last.sent) throw new Error('Clock observations arrived out of order.');
    if (last && (last.run !== v.run || last.generation !== v.generation)) this.reset();
    if (this.samples.length && Math.abs(Number(this.time(v.midpoint) - v.device)) > 50e6) { this.reset(); throw new Error('Time Stick clock stepped. Synchronize again.'); }
    this.samples = [...this.samples.filter(x => v.received - x.received <= 15000000000n), v].slice(-48);
    const minimum = Math.min(...this.samples.map(x => x.uncertainty));
    const chosen = this.samples.filter(x => x.uncertainty <= minimum + 250000), origin = chosen[0];
    this.host = origin.midpoint;
    const xs = chosen.map(x => Number(x.midpoint - this.host)), ys = chosen.map(x => Number(x.device - origin.device));
    const mx = xs.reduce((a, b) => a + b) / xs.length, my = ys.reduce((a, b) => a + b) / ys.length;
    const xx = xs.reduce((a, x) => a + (x - mx) ** 2, 0);
    this.fitted = chosen.length >= 4 && Math.max(...xs) - Math.min(...xs) >= 500e6 && xx > 0;
    this.rate = this.fitted ? xs.reduce((a, x, i) => a + (x - mx) * (ys[i] - my), 0) / xx : 1;
    if (!Number.isFinite(this.rate) || Math.abs(this.rate - 1) > .002) { this.reset(); throw new Error('Clock rate is outside the supported range.'); }
    const intercept = my - this.rate * mx; this.device = origin.device + BigInt(Math.round(intercept));
    this.residual = Math.max(...ys.map((y, i) => Math.abs(y - intercept - this.rate * xs[i])));
    this.uncertainty = Math.max(...chosen.map(x => x.uncertainty)) + this.residual + 1000;
  }
}
