// Phase in ns, t in milliseconds. Subtract epoch timestamps before conversion to Number.
const mean = (a) => a.reduce((x, y) => x + y, 0) / a.length;
const span = (a) => Math.max(...a) - Math.min(...a);
const peak = (a) => Math.max(...a.map(Math.abs));
const check = (ok, reason) => {
  if (!ok) throw Error(reason);
};
export const defaults = {
  bias: 0,
  cutoff: 0.1,
  window: 10,
  percent: 1,
  band: 150000,
  selection: "fast",
  tail: 0,
};
export const names = {
  te: "Time error",
  tie: "Time interval error",
  cte: "Constant TE · 1000 s",
  dynamic: "Dynamic TE",
  low: "Low-pass TE",
  high: "High-pass TE",
  frequency: "Frequency error",
  mtie: "MTIE",
  tdev: "TDEV",
  matie: "MATIE",
  mafe: "MAFE",
  delay: "Mean path delay",
  forward: "Forward PDV",
  reverse: "Reverse PDV",
  chosen: "Selected two-way TE",
  chosenF: "Selected forward PDV",
  chosenR: "Selected reverse PDV",
  fpp: "Forward floor packets",
  rpp: "Reverse floor packets",
  bracket: "Read span",
  pulse: "Pulse width",
  rate: "Signal frequency",
  duty: "Duty cycle",
  ql: "ESMC quality code",
  iat: "Arrival interval",
  missing: "Sequence gaps",
};
export const unit = (k) =>
  ({
    frequency: "ppb",
    mafe: "ppb",
    rate: "Hz",
    duty: "%",
    fpp: "%",
    rpp: "%",
    ql: "code",
    iat: "ms",
    missing: "packets",
  })[k] || "ns";
export const tauKeys = ["mtie", "tdev", "mafe", "matie"];
export function exchange(row) {
  const stamp = (x) => {
    check(
      (typeof x === "string" && /^-?\d{1,25}$/.test(x)) ||
        Number.isSafeInteger(x),
      "Use integer nanoseconds, quoted in JSON for full epoch timestamps.",
    );
    return BigInt(x);
  };
  const [a, b, c, d] = [row.t1_ns, row.t2_ns, row.t3_ns, row.t4_ns].map(stamp);
  check(d >= a && c >= b, "Invalid timestamp order within an exchange.");
  const diff = (x, y) => {
    const v = Number(x - y);
    check(Number.isSafeInteger(v), "Clock difference exceeds safe range.");
    return v;
  };
  const f = diff(b, a) - Number(row.cf_ns ?? 0),
    r = diff(d, c) - Number(row.cr_ns ?? 0);
  check(
    Number.isFinite(f + r) && f + r >= 0,
    "Invalid correction or negative path delay.",
  );
  return {
    t: Number(row.t ?? Number(a) / 1e6),
    f,
    r,
    delay: (f + r) / 2,
    offset: (f - r) / 2,
  };
}

// Overlapping windows at octave intervals. An interval of m periods spans m+1 samples.
export function wander(a, dt) {
  const n = a.length,
    out = [],
    sums = [0];
  for (const v of a) sums.push(sums.at(-1) + (v - a[0]));
  for (let m = 1; m < n; m *= 2) {
    const lo = [],
      hi = [];
    let l = 0,
      h = 0,
      mtie = 0,
      matie = 0,
      sq = 0,
      terms = 0;
    for (let i = 0; i < n; i++) {
      while (lo[l] < i - m) l++;
      while (hi[h] < i - m) h++;
      while (lo.length > l && a[lo.at(-1)] >= a[i]) lo.pop();
      while (hi.length > h && a[hi.at(-1)] <= a[i]) hi.pop();
      lo.push(i);
      hi.push(i);
      if (i >= m) mtie = Math.max(mtie, a[hi[h]] - a[lo[l]]);
      if (i + 2 * m <= n) {
        const z = sums[i + 2 * m] - 2 * sums[i + m] + sums[i];
        matie = Math.max(matie, Math.abs(z) / m);
        if (i + 3 * m <= n) {
          const z2 = sums[i + 3 * m] - 2 * sums[i + 2 * m] + sums[i + m];
          sq += ((z2 - z) / m) ** 2;
          terms++;
        }
      }
    }
    out.push({
      tau: m * dt,
      mtie,
      ...(terms ? { tdev: Math.sqrt(sq / (6 * terms)) } : {}),
      ...(2 * m <= n ? { matie, mafe: matie / (m * dt) } : {}),
    });
  }
  return out;
}
function select(values, floor, o) {
  const a = values.slice().sort((a, b) => a - b);
  let chosen;
  if (o.selection === "fast")
    chosen = a.slice(0, Math.ceil((a.length * o.percent) / 100));
  else if (o.selection === "band")
    chosen = a.filter((x) => x - floor <= o.band);
  else {
    let start = 0,
      count = 0;
    for (let l = 0, r = 0; r < a.length; r++) {
      while (a[r] - a[l] > o.band) l++;
      if (r - l + 1 > count) {
        start = l;
        count = r - l + 1;
      }
    }
    chosen = a.slice(start, start + count);
  }
  return chosen.length ? mean(chosen) : null;
}
function packets(rows, dt, o, series, stats) {
  const twoWay = rows.every((v) => Number.isFinite(v.r));
  const floor = (k) => Math.min(...rows.map((r) => r[k])),
    f = floor("f"),
    r = twoWay ? floor("r") : null;
  const put = (k, x, y) => (series[k] ??= []).push([x, y]);
  const groups = new Map();
  const t0 = rows[0].t,
    end = rows.at(-1).t + dt * 1000;
  for (const v of rows) {
    put("forward", v.t / 1000, v.f - f);
    if (twoWay) put("reverse", v.t / 1000, v.r - r);
    const i = Math.floor((v.t - t0) / (1000 * o.window));
    if (!groups.has(i)) groups.set(i, []);
    groups.get(i).push(v);
  }
  const windows =
    dt > o.window ? 0 : Math.floor((end - t0 + 0.0001) / (o.window * 1000));
  stats["Full windows"] = windows;
  for (const [i, a] of groups) {
    if (i >= windows) continue;
    const x = t0 / 1000 + (i + 1) * o.window;
    for (const [key, id, base] of twoWay
      ? [
          ["f", "fpp", f],
          ["r", "rpp", r],
        ]
      : [["f", "fpp", f]])
      put(
        id,
        x,
        (100 * a.filter((v) => v[key] - base <= o.band).length) / a.length,
      );
    const left = select(
        a.map((v) => v.f),
        f,
        o,
      ),
      right = twoWay
        ? select(
            a.map((v) => v.r),
            r,
            o,
          )
        : null;
    if (left != null) put("chosenF", x, left - f);
    if (right != null) put("chosenR", x, right - r);
    if (left != null && right != null)
      put("chosen", x, (left - right) / 2 - o.bias);
  }
  if (twoWay) stats["Paired windows"] = series.chosen?.length || 0;
  if (series.chosen)
    stats["Selected pk-pk · ns"] = span(series.chosen.map((p) => p[1]));
}
export function relative(rows, refs) {
  const a = refs.filter((v) => Number.isFinite(v.offset));
  check(a.length >= 2, "Reference needs at least two phase readings.");
  const nominal = (a.at(-1).t - a[0].t) / (a.length - 1);
  let j = 1;
  const out = [];
  for (const v of rows) {
    if (v.t < a[0].t || v.t > a.at(-1).t) continue;
    while (j < a.length - 1 && a[j].t < v.t) j++;
    const u = a[j - 1],
      w = a[j],
      dt = w.t - u.t;
    if (!(dt > 0) || dt > 2 * nominal) continue;
    const offset =
      v.offset - u.offset - (w.offset - u.offset) * ((v.t - u.t) / dt);
    if (Number.isFinite(offset)) out.push({ t: v.t, offset });
  }
  return out;
}
export function analyze(input, settings = {}, reference = null) {
  const o = { ...defaults, ...settings },
    series = {},
    stats = {},
    warnings = [];
  check(
    [o.bias, o.cutoff, o.window, o.percent, o.band, o.tail].every(
      Number.isFinite,
    ) &&
      o.cutoff > 0 &&
      o.window > 0 &&
      o.band >= 0 &&
      o.percent > 0 &&
      o.percent <= 100 &&
      o.tail >= 0,
    "Check filter, window, selection and band settings.",
  );
  let rows = input.slice(-50000);
  if (reference) rows = relative(rows, reference);
  if (rows.length && o.tail)
    rows = rows.filter((v) => v.t >= rows.at(-1).t - o.tail * 1000);
  const n = rows.length;
  check(
    n >= 2,
    reference
      ? "No overlapping phase samples. Check the reference and time base."
      : "Waiting for at least two samples.",
  );
  let diffs = [];
  for (let i = 0; i < n; i++) {
    const t = rows[i].t;
    check(
      Number.isFinite(t) && Math.abs(t) < 8.64e15 && (!i || t > rows[i - 1].t),
      "Timestamps must increase strictly.",
    );
    if (i) diffs.push((t - rows[i - 1].t) / 1000);
  }
  const dt = diffs.slice().sort((a, b) => a - b)[Math.floor(diffs.length / 2)],
    duration = (rows.at(-1).t - rows[0].t) / 1000;
  const irregular = diffs.filter((v) => Math.abs(v / dt - 1) > 0.1).length;
  const xy = (values) => values.map((y, i) => [rows[i].t / 1000, y]);
  stats.Samples = n;
  stats["Span · s"] = duration;
  stats["Cadence · Hz"] = 1 / dt;
  if (irregular)
    warnings.push(
      `${irregular} intervals outside ±10% of median. Wander curves suppressed.`,
    );
  for (const k of [
    "delay",
    "bracket",
    "pulse",
    "rate",
    "duty",
    "ql",
    "iat",
    "missing",
  ]) {
    const a = rows.filter((r) => Number.isFinite(r[k]));
    if (a.length) series[k] = a.map((r) => [r.t / 1000, r[k]]);
  }
  if (series.ql)
    stats["QL changes"] = series.ql
      .slice(1)
      .filter((v, i) => v[1] !== series.ql[i][1]).length;
  if (series.missing)
    stats["Sequence gaps"] = series.missing.reduce((s, v) => s + v[1], 0);
  if (rows.every((r) => Number.isFinite(r.offset))) {
    const a = rows.map((r) => r.offset - o.bias),
      c = mean(a);
    const dyn = a.map((v) => v - c);
    stats["Mean TE · ns"] = c;
    stats["Max |TE| · ns"] = peak(a);
    stats["TE pk-pk · ns"] = span(a);
    stats["RMS dynamic · ns"] = Math.sqrt(mean(dyn.map((v) => v * v)));
    series.te = xy(a);
    series.tie = xy(a.map((v) => v - a[0]));
    series.dynamic = xy(dyn);
    let low = a[0];
    const lp = a.map((v, i) =>
      i
        ? (low +=
            -Math.expm1(-2 * Math.PI * o.cutoff * diffs[i - 1]) * (v - low))
        : low,
    );
    series.low = xy(lp);
    series.high = xy(a.map((v, i) => v - lp[i]));
    const center = mean(rows.map((r) => (r.t - rows[0].t) / 1000));
    const times = rows.map((r) => (r.t - rows[0].t) / 1000 - center);
    stats["Slope · ppb"] =
      mean(dyn.map((v, i) => v * times[i])) / mean(times.map((v) => v * v));
    series.frequency = diffs.map((d, i) => [
      rows[i + 1].t / 1000,
      (a[i + 1] - a[i]) / d,
    ]);
    if (!irregular) {
      // Fixed duration, trailing sample mean. A short capture is never a cTE result.
      if (duration >= 1000 && dt <= 1) {
        let first = 0,
          sum = 0;
        const constant = [];
        for (let i = 0; i < n; i++) {
          sum += a[i];
          const start = rows[i].t - 1000000;
          if (start < rows[0].t) continue;
          while (rows[first].t <= start) sum -= a[first++];
          constant.push([rows[i].t / 1000, sum / (i - first + 1)]);
        }
        series.cte = constant;
        stats["Last cTE · ns"] = constant.at(-1)[1];
      }
      const w = wander(a, duration / (n - 1));
      for (const k of tauKeys) {
        const v = w
          .filter((p) => Number.isFinite(p[k]))
          .map((p) => [p.tau, p[k]]);
        if (v.length) series[k] = v;
      }
    }
    if (o.cutoff >= 0.5 / dt)
      warnings.push("Filter corner reaches Nyquist. Reduce the cutoff.");
  } else if (rows.some((r) => Number.isFinite(r.offset)))
    warnings.push("Incomplete phase data. TE results suppressed.");
  if (rows.every((v) => Number.isFinite(v.f))) {
    if (dt > o.window)
      warnings.push("Selection window is shorter than the sample period.");
    packets(rows, dt, o, series, stats);
  }
  check(
    Object.keys(series).length,
    "Choose a phase or supported signal source.",
  );
  return {
    series,
    stats,
    warnings,
    first: rows[0].t,
    last: rows.at(-1).t,
    irregular,
  };
}

// A curve is defined only over its stated observation intervals. Interpolate linearly.
export function masks(text) {
  const all = new Map();
  for (const line of text
    .trim()
    .split(/\r?\n/)
    .filter((s) => s.trim())) {
    const [name, key, x, y, ...rest] = line.split(",").map((s) => s.trim());
    check(
      name &&
        tauKeys.includes(key) &&
        x &&
        y &&
        !rest.length &&
        +x > 0 &&
        +y >= 0 &&
        Number.isFinite(+x + +y),
      "Use mask name,metric,tau seconds,limit. Metrics: mtie, tdev, matie, mafe.",
    );
    const id = JSON.stringify([name, key]);
    if (!all.has(id)) all.set(id, { name, key, points: [] });
    const points = all.get(id).points;
    check(
      !points.length || points.at(-1)[0] < +x,
      "Sort each mask by increasing tau.",
    );
    points.push([+x, +y]);
  }
  check(all.size <= 6, "Use at most six mask curves.");
  return [...all.values()];
}
export function assess(data, curve) {
  const violations = [];
  let tested = 0,
    worst = -Infinity,
    at = null;
  const a = curve.points;
  let j = 0;
  for (const [x, y] of data || []) {
    if (!Number.isFinite(y) || x < a[0][0] || x > a.at(-1)[0]) continue;
    while (j + 1 < a.length && a[j + 1][0] <= x) j++;
    const [t, h] = a[j],
      limit =
        x === t ? h : h + ((x - t) / (a[j + 1][0] - t)) * (a[j + 1][1] - h);
    tested++;
    const excess = curve.minimum ? limit - y : Math.abs(y) - limit;
    if (excess > worst) {
      worst = excess;
      at = x;
    }
    if (excess > 0) violations.push({ x, y, limit });
  }
  const covered =
    data?.length && data[0][0] <= a[0][0] && data.at(-1)[0] >= a.at(-1)[0];
  return {
    tested,
    at,
    margin: tested ? -worst : null,
    violations,
    status: violations.length
      ? "FAIL"
      : !tested || !covered
        ? "INCOMPLETE"
        : "PASS",
  };
}
