// Pure, deterministic scalar signal graph. No hardware actuation or dynamic code execution.
export const library = Object.create(null);
const add = (group, name, ports, defaults, evaluate) =>
  (library[name] = {
    group,
    ports: ports ? ports.split(" ") : [],
    defaults,
    evaluate,
  });
export const total = (a) => a.reduce((s, x) => s + x, 0);
export const mean = (a) => total(a) / a.length;
export const rms = (a) => Math.sqrt(mean(a.map((x) => x * x)));
export const sd = (a) => {
  const m = mean(a);
  return rms(a.map((v) => v - m));
};
export function quantile(a, q) {
  const b = [...a].sort((a, b) => a - b),
    k = (b.length - 1) * q,
    i = Math.floor(k);
  return b[i] + ((b[i + 1] ?? b[i]) - b[i]) * (k - i);
}
const clamp = (x, l, h) => Math.max(l, Math.min(x, h));
const roll = (s, x, n) => {
  s.a ??= [];
  s.a.push(x);
  if (s.a.length > clamp(Math.floor(n), 1, 8192)) s.a.shift();
  return s.a;
};
const last = (s, v) => {
  const p = s.last;
  s.last = v;
  return p;
};
const tau = 2 * Math.PI;
const freq = (a, d) => {
  const mid = (a.length - 1) / 2;
  return a.length < 2
    ? 0
    : a.reduce((s, x, i) => s + x * (i - mid), 0) /
        (((a.length * (a.length ** 2 - 1)) / 12) * d);
};
const unary = {
  Abs: Math.abs,
  Sqrt: Math.sqrt,
  Cbrt: Math.cbrt,
  Negate: (x) => -x,
  Reciprocal: (x) => 1 / x,
  Square: (x) => x * x,
  Cube: (x) => x * x * x,
  Sign: Math.sign,
  Exp: Math.exp,
  Log: Math.log,
  Log10: Math.log10,
  Log2: Math.log2,
  Floor: Math.floor,
  Ceil: Math.ceil,
  Round: Math.round,
  Truncate: Math.trunc,
  Sin: Math.sin,
  Cos: Math.cos,
  Tan: Math.tan,
  Asin: Math.asin,
  Acos: Math.acos,
  Atan: Math.atan,
  Sinh: Math.sinh,
  Cosh: Math.cosh,
  Tanh: Math.tanh,
  Degrees: (x) => (x * 180) / Math.PI,
  Radians: (x) => (x * Math.PI) / 180,
  "Amplitude dB": (x) => 20 * Math.log10(Math.abs(x)),
  "Power dB": (x) => 10 * Math.log10(x),
  "dB to ratio": (x) => 10 ** (x / 20),
};
const binary = {
  Add: (x, y) => x + y,
  Subtract: (x, y) => x - y,
  Multiply: (x, y) => x * y,
  Divide: (x, y) => x / y,
  Remainder: (x, y) => x % y,
  Power: Math.pow,
  Minimum: Math.min,
  Maximum: Math.max,
  Atan2: Math.atan2,
  Hypot: Math.hypot,
  Midpoint: (x, y) => (x + y) / 2,
  "Absolute delta": (x, y) => Math.abs(x - y),
  "Percent error": (x, y) => (100 * (x - y)) / y,
};
for (const [k, f] of Object.entries(unary))
  add("Math", k, "x", {}, ([x]) => f(x));
for (const [k, f] of Object.entries(binary))
  add("Math", k, "x y", {}, ([x, y]) => f(x, y));
const sources = {
  Constant: [{ value: 1 }, (p) => p.value],
  Time: [{}, (p, c) => c.t],
  Sample: [{}, (p, c) => c.i],
  Sine: [
    { amplitude: 30, hz: 0.3, phase: 0, bias: 0 },
    (p, c) => p.bias + p.amplitude * Math.sin(tau * (c.t * p.hz + p.phase)),
  ],
  Squarewave: [
    { amplitude: 1, hz: 1, duty: 0.5 },
    (p, c) => ((c.t * p.hz) % 1 < p.duty ? p.amplitude : 0),
  ],
  Triangle: [
    { amplitude: 1, hz: 0.1 },
    (p, c) => p.amplitude * (1 - 4 * Math.abs(0.5 - ((c.t * p.hz) % 1))),
  ],
  Sawtooth: [
    { amplitude: 1, hz: 0.2 },
    (p, c) => p.amplitude * (2 * ((c.t * p.hz) % 1) - 1),
  ],
  Ramp: [{ slope: 1, bias: 0 }, (p, c) => p.bias + c.t * p.slope],
  Step: [
    { at: 5, before: 0, after: 100 },
    (p, c) => (c.t < p.at ? p.before : p.after),
  ],
  Burst: [
    { start: 2, end: 3, amplitude: 100 },
    (p, c) => (c.t >= p.start && c.t < p.end ? p.amplitude : 0),
  ],
  Chirp: [
    { startHz: 0.05, sweep: 0.01, amplitude: 1 },
    (p, c) =>
      p.amplitude * Math.sin(tau * c.t * (p.startHz + 0.5 * p.sweep * c.t)),
  ],
  "White noise": [{ sigma: 5 }, (p, c) => p.sigma * c.normal()],
  "Random walk": [
    { sigma: 2 },
    (p, c, s) => (s.v = (s.v || 0) + p.sigma * Math.sqrt(c.dt) * c.normal()),
  ],
  Oscillator: [
    { initial: 0, skewPpb: 1, drift: 0.01, jitterNs: 4 },
    (p, c) =>
      p.initial +
      p.skewPpb * c.t +
      (p.drift * c.t * c.t) / 2 +
      p.jitterNs * c.normal(),
  ],
  Measurement: [{ field: "offset" }, (p, c) => c.row?.[p.field]],
};
for (const [k, [p, f]] of Object.entries(sources))
  add("Sources", k, "", p, (_, p, s, c) => f(p, c, s));

// Expression grammar is restricted to numbers, x/y/t, parentheses, arithmetic and one-argument functions.
export function expression(input) {
  if (input.length > 256) throw Error("Expression exceeds 256 characters");
  const tokens =
    input.match(
      /(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?|[a-zA-Z][a-zA-Z0-9]*|\S/g,
    ) || [];
  const functions = new Map(
    Object.entries(unary).map(([k, v]) => [k.toLowerCase(), v]),
  );
  let i = 0;
  function parse(min = 0) {
    const tk = tokens[i++];
    let fn;
    if (tk === "(") {
      fn = parse();
      if (tokens[i++] !== ")") throw Error("Missing )");
    } else if (tk === "-") {
      const a = parse(3);
      fn = (v) => -a(v);
    } else if (["x", "y", "t"].includes(tk)) fn = (v) => v[tk];
    else if (tk === "pi") fn = () => Math.PI;
    else if (functions.has(tk) && tokens[i] === "(") {
      const a = parse(4);
      fn = (v) => functions.get(tk)(a(v));
    } else if (Number.isFinite(Number(tk))) fn = () => Number(tk);
    else throw Error("Expected a number, x, y, t or function");
    while (i < tokens.length) {
      const op = tokens[i],
        prec = { "+": 1, "-": 1, "*": 2, "/": 2, "%": 2, "^": 3 }[op];
      if (typeof prec !== "number" || prec < min) break;
      i++;
      const l = fn,
        r = parse(prec + (op === "^" ? 0 : 1));
      fn = (v) =>
        binary[
          {
            "+": "Add",
            "-": "Subtract",
            "*": "Multiply",
            "/": "Divide",
            "%": "Remainder",
            "^": "Power",
          }[op]
        ](l(v), r(v));
    }
    return fn;
  }
  const f = parse();
  if (i !== tokens.length) throw Error("Unexpected expression token");
  return f;
}
add(
  "Math",
  "Formula",
  "x y",
  { expression: "sqrt(x^2 + y^2)" },
  ([x, y], p, s, c) => (s.fn ??= expression(p.expression))({ x, y, t: c.t }),
);
add(
  "Math",
  "Scale",
  "x",
  { gain: 1, bias: 0 },
  ([x], p) => x * p.gain + p.bias,
);
add("Math", "Clamp", "x", { min: -50, max: 50 }, ([x], p) =>
  clamp(x, p.min, p.max),
);
add(
  "Math",
  "Quantize",
  "x",
  { step: 1 },
  ([x], p) => Math.round(x / p.step) * p.step,
);
add("Math", "Deadband", "x", { width: 3 }, ([x], p) =>
  Math.abs(x) < p.width ? 0 : x,
);
add(
  "Math",
  "Blend",
  "x y",
  { weight: 0.5 },
  ([x, y], p) => p.weight * x + (1 - p.weight) * y,
);
add(
  "Math",
  "Polynomial",
  "x",
  { a: 1, b: 0, c: 0 },
  ([x], p) => p.a * x * x + p.b * x + p.c,
);
add(
  "Math",
  "Modulo",
  "x",
  { period: 1e9 },
  ([x], p) => ((x % p.period) + p.period) % p.period,
);
add(
  "Timing",
  "Wrap phase",
  "ns",
  { period: 1e9 },
  ([x], p) => x - Math.round(x / p.period) * p.period,
);
add("Timing", "Unwrap phase", "ns", { period: 1e9 }, ([x], p, s) => {
  let dx = x - (last(s, x) ?? x);
  return (s.v = (s.v ?? x) + dx - Math.round(dx / p.period) * p.period);
});
add(
  "Timing",
  "Frequency error",
  "ns",
  {},
  ([x], p, s, c) => (x - (last(s, x) ?? x)) / c.dt,
);
add(
  "Timing",
  "Integrate phase",
  "ppb",
  {},
  ([x], p, s, c) => (s.v = (s.v || 0) + x * c.dt),
);
add(
  "Timing",
  "Time interval",
  "start stop",
  { cableNs: 0 },
  ([x, y], p) => y - x - p.cableNs,
);
add(
  "Timing",
  "PTP offset",
  "forward reverse",
  { asymmetry: 0 },
  ([x, y], p) => (x - y) / 2 - p.asymmetry,
);
add("Timing", "PTP delay", "forward reverse", {}, ([x, y]) => (x + y) / 2);
add(
  "Timing",
  "ns to cycles",
  "ns",
  { MHz: 25 },
  ([x], p) => (x * p.MHz) / 1000,
);
add(
  "Timing",
  "cycles to ns",
  "cycles",
  { MHz: 25 },
  ([x], p) => (x * 1000) / p.MHz,
);
add(
  "Timing",
  "ppb to Hz",
  "ppb",
  { nominal: 1e7 },
  ([x], p) => x * 1e-9 * p.nominal,
);
add(
  "Timing",
  "Hz to ppb",
  "Hz",
  { nominal: 1e7 },
  ([x], p) => (x / p.nominal - 1) * 1e9,
);
add(
  "Timing",
  "ns to degrees",
  "ns",
  { nominalHz: 1e7 },
  ([x], p) => 360 * x * p.nominalHz * 1e-9,
);
add("Timing", "Edge period", "gate", { threshold: 0.5 }, ([x], p, s, c) => {
  if ((last(s, x) ?? x) < p.threshold && x >= p.threshold) {
    if (s.edge != null) s.period = c.t - s.edge;
    s.edge = c.t;
  }
  return s.period;
});
add(
  "Filters",
  "Low pass",
  "x",
  { tau: 1 },
  ([x], p, s, c) =>
    (s.v = (s.v ?? x) + (x - (s.v ?? x)) * (1 - Math.exp(-c.dt / p.tau))),
);
add(
  "Filters",
  "High pass",
  "x",
  { tau: 2 },
  ([x], p, s, c) =>
    (s.v = Math.exp(-c.dt / p.tau) * ((s.v || 0) + x - (last(s, x) ?? x))),
);
add(
  "Filters",
  "Slew limit",
  "x",
  { perSecond: 50 },
  ([x], p, s, c) =>
    (s.v = clamp(
      x,
      (s.v ?? x) - p.perSecond * c.dt,
      (s.v ?? x) + p.perSecond * c.dt,
    )),
);
add("Filters", "Delay", "x", { samples: 10 }, ([x], p, s) => {
  const a = roll(s, x, p.samples + 1);
  return a.length > p.samples ? a[0] : undefined;
});
add("Filters", "Delta", "x", {}, ([x], p, s) => x - (last(s, x) ?? x));
add(
  "Filters",
  "Integral",
  "x",
  {},
  ([x], p, s, c) => (s.v = (s.v || 0) + 0.5 * (x + (last(s, x) ?? x)) * c.dt),
);
add(
  "Filters",
  "Derivative",
  "x",
  {},
  ([x], p, s, c) => (x - (last(s, x) ?? x)) / c.dt,
);
add("Filters", "FIR", "x", { taps: "0.25,0.5,0.25" }, ([x], p, s) => {
  const taps = (s.taps ??= p.taps.split(",").map(Number));
  if (!taps.every(Number.isFinite) || taps.length > 128)
    throw Error("Check filter taps");
  return roll(s, x, taps.length).reduceRight(
    (v, u, i, a) => v + u * taps[a.length - 1 - i],
    0,
  );
});
add("Filters", "Notch", "x", { hz: 1, q: 3 }, ([x], p, s, c) => {
  if (p.hz * c.dt >= 0.5) throw Error("Notch exceeds Nyquist frequency");
  const w = tau * p.hz * c.dt,
    b = -2 * Math.cos(w),
    alpha = Math.sin(w) / (2 * p.q);
  const y =
    (x +
      b * (s.x1 || 0) +
      (s.x2 || 0) -
      b * (s.y1 || 0) -
      (1 - alpha) * (s.y2 || 0)) /
    (1 + alpha);
  s.x2 = s.x1;
  s.x1 = x;
  s.y2 = s.y1;
  s.y1 = y;
  return y;
});
const stats = {
  Mean: mean,
  Sum: total,
  RMS: rms,
  "Standard deviation": sd,
  Variance: (a) => sd(a) ** 2,
  Median: (a) => quantile(a, 0.5),
  "Peak to peak": (a) => Math.max(...a) - Math.min(...a),
  Min: (a) => Math.min(...a),
  Max: (a) => Math.max(...a),
  "Absolute peak": (a) => Math.max(...a.map(Math.abs)),
  P95: (a) => quantile(a, 0.95),
  P99: (a) => quantile(a, 0.99),
  MAD: (a) => {
    const m = quantile(a, 0.5);
    return quantile(
      a.map((x) => Math.abs(x - m)),
      0.5,
    );
  },
  "Linear slope": freq,
  "Remove trend": (a, d) =>
    a.at(-1) - mean(a) - (freq(a, d) * d * (a.length - 1)) / 2,
  "Z score": (a) => (sd(a) ? (a.at(-1) - mean(a)) / sd(a) : 0),
  "Crest factor": (a) => Math.max(...a.map(Math.abs)) / rms(a),
};
for (const [k, f] of Object.entries(stats))
  add("Statistics", k, "x", { window: 32 }, ([x], p, s, c) =>
    f(roll(s, x, p.window), c.dt),
  );
for (const key of ["Covariance", "Correlation", "Linear fit"])
  add("Statistics", key, "x y", { window: 32 }, ([x, y], p, s) => {
    const a = roll(s, x, p.window),
      b = roll((s.b ??= {}), y, p.window),
      mx = mean(a),
      my = mean(b),
      cov = mean(a.map((v, i) => (v - mx) * (b[i] - my)));
    return key === "Covariance"
      ? cov
      : key === "Correlation"
        ? cov / (sd(a) * sd(b))
        : my + (cov / sd(a) ** 2) * (x - mx);
  });
for (const [k, f] of Object.entries({
  Greater: (x, y) => x > y,
  Less: (x, y) => x < y,
  Equal: (x, y) => x === y,
  AND: (x, y) => x && y,
  OR: (x, y) => x || y,
  XOR: (x, y) => !!x !== !!y,
}))
  add("Logic", k, "x y", {}, ([x, y]) => Number(!!f(x, y)));
add("Logic", "NOT", "x", {}, ([x]) => +!x);
add("Logic", "Switch", "gate true false", {}, ([g, a, b]) => (g ? a : b));
add("Logic", "Sample and hold", "x gate", {}, ([x, g], p, s) =>
  g ? (s.v = x) : s.v,
);
add("Logic", "Threshold", "x", { level: 20 }, ([x], p) => +(x > p.level));
add(
  "Logic",
  "Hysteresis",
  "x",
  { low: 5, high: 20 },
  ([x], p, s) => (s.v = x > p.high ? 1 : x < p.low ? 0 : s.v || 0),
);
add("Logic", "Counter", "gate", {}, ([x], p, s) => {
  const prev = last(s, x);
  return (s.count = (s.count || 0) + Number(!prev && !!x));
});
add("Logic", "Rising edge", "gate", {}, ([x], p, s) => +(!last(s, x) && x > 0));
add("Logic", "Pulse stretch", "gate", { seconds: 2 }, ([x], p, s, c) => {
  if (x) s.until = c.t + p.seconds;
  return +(s.until > c.t);
});
add("Logic", "Decimate", "x", { factor: 5 }, ([x], p, s, c) =>
  c.i % p.factor === 0 ? x : undefined,
);
add(
  "Servo",
  "PI controller",
  "error",
  { kp: 0.35, ki: 0.025, limit: 50000 },
  ([x], p, s, c) => {
    s.bias = clamp((s.bias || 0) - p.ki * x * c.dt, -p.limit, p.limit);
    return clamp(s.bias - p.kp * x, -p.limit, p.limit);
  },
);
add(
  "Servo",
  "LinReg controller",
  "phase",
  { window: 24, gain: 0.1 },
  ([x], p, s, c) => -freq(roll(s, x, p.window), c.dt) - p.gain * x,
);
add(
  "Servo",
  "Kalman smoother",
  "x",
  { process: 2, noise: 50 },
  ([x], p, s, c) => {
    const prior = (s.cov ?? p.noise ** 2) + c.dt * p.process ** 2,
      k = prior / (prior + p.noise ** 2);
    s.cov = prior * (1 - k);
    return (s.v = (s.v ?? x) + k * (x - (s.v ?? x)));
  },
);
for (const type of [
  "Scope",
  "Meter",
  "CSV logger",
  "JSONL logger",
  "Event logger",
  "Gated logger",
  "Alarm",
  "Histogram",
  "Spectrum",
])
  add(
    "Outputs",
    type,
    type === "Gated logger" ? "x gate" : "x",
    type === "Alarm"
      ? { absoluteLimit: 50 }
      : type.endsWith("logger")
        ? { every: 1 }
        : {},
    ([x, g], p, s, c) => {
      const changed = last(s, x) !== x;
      if (type === "Alarm") {
        const active = Math.abs(x) > p.absoluteLimit;
        if (active !== s.active && (active || s.active))
          c.log(active ? "Alarm" : "Clear", x);
        s.active = active;
      } else if (
        type.endsWith("logger") &&
        c.i % p.every === 0 &&
        (type !== "Gated logger" || g) &&
        (type !== "Event logger" || changed)
      )
        c.log(type, x);
      return x;
    },
  );

export function compile(nodes) {
  if (!Array.isArray(nodes) || nodes.length > 150)
    throw Error("Choose up to 150 blocks");
  const index = new Map(nodes.map((n) => [n.id, n])),
    seen = new Set(),
    active = new Set(),
    order = [];
  if (index.size !== nodes.length) throw Error("Duplicate block identifier");
  function visit(n) {
    const def = library[n.type];
    if (
      typeof n.type !== "string" ||
      typeof n.id !== "string" ||
      !def ||
      !/^b[0-9]+$/.test(n.id) ||
      typeof n.name !== "string" ||
      n.name.length > 72 ||
      !(Math.abs(n.x) < 1e6 && Number.isFinite(n.x)) ||
      !(Math.abs(n.y) < 1e6 && Number.isFinite(n.y)) ||
      !Array.isArray(n.in) ||
      n.in.length !== def.ports.length
    )
      throw Error("Invalid block");
    if (seen.has(n)) return;
    if (active.has(n))
      throw Error("Feedback loop. Use the servo lab for closed-loop tests.");
    active.add(n);
    for (const [k, v] of Object.entries(def.defaults)) {
      const value = n.p[k];
      if (
        typeof value !== typeof v ||
        (typeof v === "number" ? !Number.isFinite(value) : value.length > 512)
      )
        throw Error("Invalid " + k);
    }
    if (!n.p || Object.keys(n.p).length !== Object.keys(def.defaults).length)
      throw Error("Invalid parameters");
    for (const key of [
      "every",
      "samples",
      "window",
      "tau",
      "factor",
      "step",
      "q",
      "tauSamples",
      "limit",
      "velocityFactor",
      "seconds",
    ]) {
      if (key in n.p && n.p[key] <= 0) throw Error(key + " must be positive");
    }
    if (n.type === "Formula") expression(n.p.expression);
    for (const id of n.in) {
      if (id === null) continue;
      if (!index.has(id)) throw Error("Unknown wire source");
      visit(index.get(id));
    }
    active.delete(n);
    seen.add(n);
    order.push(n);
  }
  nodes.forEach(visit);
  return order;
}
export class Engine {
  constructor(nodes, log = () => {}, seed = 42) {
    this.order = compile(nodes);
    this.log = log;
    this.i = 0;
    this.time = 0;
    this.state = new Map();
    this.values = new Map();
    this.errors = new Map();
    this.random = () =>
      ((seed = (Math.imul(1664525, seed) + 1013904223) >>> 0) + 1) / 4294967297;
  }
  step(dt, row) {
    if (!Number.isFinite(dt) || dt <= 0) throw Error("Invalid sample interval");
    const c = {
      t: this.time,
      dt,
      i: this.i,
      row,
      tap: this.tap,
      random: this.random,
      normal: () =>
        Math.sqrt(-2 * Math.log(this.random())) * Math.cos(tau * this.random()),
    };
    this.errors.clear();
    for (const n of this.order) {
      const args = n.in.map((id) => this.values.get(id));
      if (!this.state.has(n.id)) this.state.set(n.id, {});
      const s = this.state.get(n.id);
      c.log = (event, value, extra = {}) =>
        this.log({
          sample: c.i,
          time: c.t,
          epochMs: row?.t,
          block: n.id,
          name: n.name,
          event,
          value,
          ...extra,
        });
      let y;
      try {
        if (args.some((v) => !Number.isFinite(v)))
          throw Error("Waiting for input");
        y = library[n.type].evaluate(args, n.p, s, c);
        if (y !== undefined && !Number.isFinite(y))
          throw Error("Outside numeric range");
      } catch (e) {
        this.errors.set(n.id, e.message);
        y = undefined;
      }
      this.values.set(n.id, y);
    }
    this.i++;
    this.time += dt;
    return this.values;
  }
}

// Additional mathematical primitives and stateful instrumentation.
for (const [name, fn] of Object.entries({
  "Log one plus": Math.log1p,
  "Exp minus one": Math.expm1,
  Asinh: Math.asinh,
  Acosh: Math.acosh,
  Atanh: Math.atanh,
  Sigmoid: (x) => 1 / (1 + Math.exp(-x)),
  Sinc: (x) => (x === 0 ? 1 : Math.sin(Math.PI * x) / (Math.PI * x)),
  Fraction: (x) => x - Math.trunc(x),
  "Wrap radians": (x) => Math.atan2(Math.sin(x), Math.cos(x)),
  "Wrap degrees": (x) => x - 360 * Math.floor((x + 180) / 360),
  "Gaussian PDF": (x) => Math.exp((-x * x) / 2) / Math.sqrt(tau),
  "Power ratio": (x) => 10 ** (x / 10),
}))
  add("Math", name, "x", {}, ([x]) => fn(x));
add("Math", "Multiply and add", "x y z", {}, ([x, y, z]) => x * y + z);
add(
  "Math",
  "Linear interpolation",
  "a b fraction",
  {},
  ([a, b, t]) => a + (b - a) * t,
);
add(
  "Math",
  "Map range",
  "x",
  { fromLow: 0, fromHigh: 1, toLow: -1, toHigh: 1 },
  ([v], p) =>
    p.toLow +
    ((v - p.fromLow) * (p.toHigh - p.toLow)) / (p.fromHigh - p.fromLow),
);
for (const [k, f] of Object.entries({
  "Complex real product": (a, b, c, d) => a * c - b * d,
  "Complex imaginary product": (a, b, c, d) => a * d + b * c,
  "Dot product": (a, b, c, d) => a * c + b * d,
  Determinant: (a, b, c, d) => a * d - b * c,
}))
  add("Math", k, "a b c d", {}, (xs) => f(...xs));
add(
  "Sources",
  "Uniform noise",
  "",
  { min: -1, max: 1 },
  (a, p, c, t) => p.min + (p.max - p.min) * t.random(),
);
add(
  "Sources",
  "Trace tap",
  "",
  { source: "", field: "offset", maxAgeMs: 500 },
  (_, p, s, c) => c.tap?.(p, c.row),
);
add(
  "Logic",
  "In range",
  "x",
  { min: -50, max: 50 },
  ([x], p) => +(x >= p.min && x <= p.max),
);
add(
  "Logic",
  "Falling edge",
  "gate",
  {},
  ([x], p, s) => +(last(s, x) > 0 && x <= 0),
);
add(
  "Logic",
  "Latch",
  "set reset",
  {},
  ([a, b], p, s) => (s.v = b ? 0 : a ? 1 : s.v || 0),
);
add("Logic", "Debounce", "gate", { samples: 3 }, ([x], p, s) => {
  const v = +!!x;
  s.n = last(s, v) === v ? s.n + 1 : 1;
  return (s.v = s.n >= p.samples ? v : s.v || 0);
});
add(
  "Logic",
  "Time high",
  "gate",
  {},
  ([x], p, s, c) => (s.v = x ? (s.v || 0) + c.dt : 0),
);
add(
  "Timing",
  "PPS residual",
  "intervalNs",
  { periodNs: 1e9 },
  ([x], p) => x - p.periodNs,
);
add(
  "Timing",
  "TAI to UTC",
  "seconds",
  { leapSeconds: 37 },
  ([x], p) => x - p.leapSeconds,
);
add(
  "Timing",
  "UTC to TAI",
  "seconds",
  { leapSeconds: 37 },
  ([x], p) => x + p.leapSeconds,
);
add(
  "Timing",
  "Cable delay",
  "meters",
  { velocityFactor: 0.66 },
  ([x], p) => (x * 1e9) / (299792458 * p.velocityFactor),
);
add(
  "Timing",
  "Drift prediction",
  "phase ppb drift",
  { horizon: 60 },
  ([x, y, d], p) => x + y * p.horizon + (d * p.horizon ** 2) / 2,
);
add(
  "Timing",
  "Temperature model",
  "celsius",
  { reference: 25, offset: 0, linear: 1, quadratic: 0 },
  ([x], p) =>
    p.offset +
    p.linear * (x - p.reference) +
    p.quadratic * (x - p.reference) ** 2,
);
for (const m of [2, 3]) {
  add(
    "Timing",
    m === 2 ? "Allan deviation" : "Hadamard deviation",
    "phaseNs",
    { tauSamples: 1, window: 64 },
    ([x], p, s, c) => {
      const n = clamp(Math.trunc(p.tauSamples), 1, 1024),
        a = roll(s, x, m * n + 1);
      if (a.length < m * n + 1) return;
      const v =
        m === 2 ? x - 2 * a[n] + a[0] : x - 3 * a[2 * n] + 3 * a[n] - a[0];
      return (
        (rms(roll((s.r ??= {}), v, p.window)) * 1e-9) /
        (n * c.dt * Math.sqrt(m === 2 ? 2 : 6))
      );
    },
  );
}
add(
  "Statistics",
  "Percentile",
  "x",
  { percentile: 99.9, window: 100 },
  ([x], p, s) =>
    quantile(roll(s, x, p.window), clamp(p.percentile, 0, 100) / 100),
);
add(
  "Statistics",
  "Trimmed mean",
  "x",
  { window: 32, trim: 0.1 },
  ([x], p, s) => {
    const a = [...roll(s, x, p.window)].sort((a, b) => a - b),
      k = Math.floor(clamp(p.trim, 0, 0.49) * a.length);
    return mean(a.slice(k, a.length - k));
  },
);
add("Statistics", "Geometric mean", "x", { window: 32 }, ([x], p, s) =>
  Math.exp(mean(roll(s, x, p.window).map(Math.log))),
);
add("Statistics", "Duty cycle", "gate", { window: 32 }, ([x], p, s) =>
  mean(roll(s, +!!x, p.window)),
);
add("Statistics", "Rolling count", "gate", { window: 32 }, ([x], p, s) =>
  total(roll(s, +!!x, p.window)),
);
for (const m of [3, 4])
  add(
    "Statistics",
    m === 3 ? "Skewness" : "Excess kurtosis",
    "x",
    { window: 64 },
    ([x], p, s) => {
      const a = roll(s, x, p.window),
        avg = mean(a),
        sigma = sd(a);
      return sigma
        ? mean(a.map((y) => ((y - avg) / sigma) ** m)) - (m === 4 ? 3 : 0)
        : 0;
    },
  );
add("Filters", "Hampel", "x", { window: 15, threshold: 3 }, ([x], p, s) => {
  const a = roll(s, x, p.window),
    median = quantile(a, 0.5),
    mad = quantile(
      a.map((v) => Math.abs(v - median)),
      0.5,
    );
  return a.length >= 5 && Math.abs(x - median) > p.threshold * 1.4826 * mad
    ? median
    : x;
});
add(
  "Filters",
  "Biquad",
  "x",
  { b0: 1, b1: 0, b2: 0, a1: 0, a2: 0 },
  ([x], p, s) => {
    const v = p.b0 * x + (s.z1 || 0);
    s.z1 = p.b1 * x - p.a1 * v + (s.z2 || 0);
    s.z2 = p.b2 * x - p.a2 * v;
    return v;
  },
);
add("Filters", "Single tone", "x", { hz: 1, window: 64 }, ([x], p, s, c) => {
  let a = roll(s, x * Math.cos(tau * p.hz * c.t), p.window),
    b = roll((s.q ??= {}), x * Math.sin(tau * p.hz * c.t), p.window);
  return 2 * Math.hypot(mean(a), mean(b));
});
add(
  "Servo",
  "PID controller",
  "error",
  { kp: 0.35, ki: 0.025, kd: 0.01, limit: 50000 },
  ([x], p, s, c) => {
    s.i = clamp((s.i || 0) + c.dt * p.ki * x, -p.limit, p.limit);
    return clamp(
      -p.kp * x - s.i - (p.kd * (x - (last(s, x) ?? x))) / c.dt,
      -p.limit,
      p.limit,
    );
  },
);
add(
  "Servo",
  "Alpha beta tracker",
  "phase",
  { alpha: 0.25, beta: 0.05 },
  ([x], p, s, c) => {
    const prior = (s.phase ?? x) + (s.v || 0) * c.dt,
      error = x - prior;
    s.v = (s.v || 0) + (p.beta * error) / c.dt;
    return (s.phase = prior + p.alpha * error);
  },
);
add(
  "Outputs",
  "Triggered recorder",
  "x gate",
  { before: 40, after: 60 },
  ([x, g], p, s, c) => {
    const row = { sample: c.i, time: c.t, epochMs: c.row?.t, value: x };
    s.buf ??= [];
    if (g && !last(s, 1)) {
      for (const saved of s.buf) c.log("Pre-trigger", saved.value, saved);
      c.log("Trigger", x);
      s.remaining = clamp(Math.trunc(p.after), 0, 10000);
      s.buf = [];
    } else if (s.remaining > 0) {
      c.log("Post-trigger", x);
      s.remaining--;
    }
    if (!g) s.last = 0;
    s.buf.push(row);
    if (s.buf.length > clamp(Math.trunc(p.before), 0, 1024)) s.buf.shift();
    return x;
  },
);
add("Outputs", "Delta logger", "x", { minChange: 1 }, ([x], p, s, c) => {
  if (s.logged == null || Math.abs(x - s.logged) >= p.minChange) {
    c.log("Delta logger", x);
    s.logged = x;
  }
  return x;
});
add("Outputs", "Interval logger", "x", { seconds: 1 }, ([x], p, s, c) => {
  if (s.next == null || c.t + 1e-8 >= s.next) {
    c.log("Interval logger", x);
    s.next = c.t + p.seconds;
  }
  return x;
});
add("Outputs", "Summary logger", "x", { samples: 100 }, ([x], p, s, c) => {
  s.a ??= [];
  s.a.push(x);
  if (s.a.length >= clamp(p.samples, 1, 8192)) {
    const a = s.a;
    s.a = [];
    c.log("Summary", mean(a), {
      size: a.length,
      min: Math.min(...a),
      max: Math.max(...a),
      sigma: sd(a),
      rms: rms(a),
    });
  }
  return x;
});
