import { mean, rms, sd, quantile } from "./blocks.mjs";
import { $, fmt, esc, palette } from "./ui.mjs";
export function stats(a) {
  if (!a.length) return {};
  const abs = a.map(Math.abs);
  return {
    N: a.length,
    Mean: mean(a),
    RMS: rms(a),
    Sigma: sd(a),
    "P95 |x|": quantile(abs, 0.95),
    "P99 |x|": quantile(abs, 0.99),
    "Pk-pk": Math.max(...a) - Math.min(...a),
    Min: Math.min(...a),
    Max: Math.max(...a),
  };
}
// Overlapping frequency stability estimates from uniform phase in ns.
export function stability(a, dt, kind) {
  const out = [];
  for (let m = 1; 2 * m < a.length; m *= 2) {
    const tau = m * dt;
    if (kind === "MTIE") {
      let lo = [],
        hi = [],
        peak = 0;
      a.forEach((v, i) => {
        while (lo.length && lo[0] < i - m) lo.shift();
        while (hi.length && hi[0] < i - m) hi.shift();
        while (lo.length && a[lo.at(-1)] >= v) lo.pop();
        while (hi.length && a[hi.at(-1)] <= v) hi.pop();
        lo.push(i);
        hi.push(i);
        peak = Math.max(peak, a[hi[0]] - a[lo[0]]);
      });
      out.push([tau, peak]);
      continue;
    }
    let d = a.slice(2 * m).map((v, i) => v - 2 * a[i + m] + a[i]);
    if (kind === "HDEV") d = d.slice(m).map((v, i) => v - d[i]);
    if (kind === "MDEV" || kind === "TDEV") {
      let sum = 0;
      d = d.map((v, i) => (sum += v - (d[i - m] ?? 0)) / m).slice(m - 1);
    }
    if (!d.length) break;
    out.push([
      tau,
      kind === "TDEV"
        ? rms(d) / Math.sqrt(6)
        : (rms(d) * 1e-9) / tau / Math.sqrt(kind === "HDEV" ? 6 : 2),
    ]);
  }
  return out;
}
export function spectrum(input, dt) {
  const n = 2 ** Math.floor(Math.log2(input.length)),
    a = input.slice(-n),
    avg = mean(a);
  const re = a.map(
      (x, i) => (x - avg) * (0.5 - 0.5 * Math.cos((2 * Math.PI * i) / n)),
    ),
    im = a.map(() => 0);
  for (let i = 1, j = 0; i < n; i++) {
    let bit = n >> 1;
    while (j & bit) {
      j ^= bit;
      bit >>= 1;
    }
    j ^= bit;
    if (i < j) [re[i], re[j]] = [re[j], re[i]];
  }
  for (let m = 2; m <= n; m *= 2)
    for (let j = 0; j < n; j += m)
      for (let k = 0; k < m / 2; k++) {
        const w = (-2 * Math.PI * k) / m,
          l = j + k,
          h = l + m / 2,
          x = re[h] * Math.cos(w) - im[h] * Math.sin(w),
          y = im[h] * Math.cos(w) + re[h] * Math.sin(w);
        re[h] = re[l] - x;
        im[h] = im[l] - y;
        re[l] += x;
        im[l] += y;
      }
  return re
    .slice(0, n / 2 + 1)
    .map((x, i) => [
      i / (dt * n),
      (Math.hypot(x, im[i]) * (i && i < n / 2 ? 4 : 2)) / n,
    ]);
}
export function project(points, kind) {
  if (!points.length || kind === "Trace") return points;
  const a = points.map((v) => v[1]);
  if (kind === "Histogram") {
    const l = Math.min(...a),
      step = (Math.max(...a) - l || 1) / 40,
      bins = Array(40).fill(0);
    a.forEach((x) => bins[Math.min(39, Math.floor((x - l) / step))]++);
    return bins.map((x, i) => [l + (i + 0.5) * step, x]);
  }
  if (kind === "CDF")
    return a
      .sort((x, y) => x - y)
      .map((x, i) => [x, ((i + 1) * 100) / a.length]);
  if (a.length < 8) return [];
  const dt = (points.at(-1)[0] - points[0][0]) / (points.length - 1);
  if (
    dt <= 0 ||
    points.some(
      ([x], i) => i && Math.abs((x - points[i - 1][0]) / dt - 1) > 0.1,
    )
  )
    return [];
  return kind === "Spectrum" ? spectrum(a, dt) : stability(a, dt, kind);
}
export const plots = [
  "Trace",
  "Histogram",
  "CDF",
  "Spectrum",
  "ADEV",
  "MDEV",
  "HDEV",
  "TDEV",
  "MTIE",
];
export function draw(
  selector,
  series,
  kind = "Trace",
  unit = "",
  compact = false,
) {
  const el = $(selector);
  if (!el?.clientWidth) return;
  if (!el.firstChild) {
    el.innerHTML = "<canvas></canvas>";
    const c = el.firstChild;
    c.onmousemove = (e) => {
      c.mx = e.offsetX;
      c.render();
    };
    c.onmouseleave = () => {
      c.mx = null;
      c.render();
    };
    c.ondblclick = () => {
      c.range = null;
      c.render();
    };
    c.onwheel = (e) => {
      e.preventDefault();
      const [x1, x2] = c.bounds || [0, 1],
        q = (e.offsetX - 94) / (c.clientWidth - 120),
        mid = x1 + (x2 - x1) * q,
        r = e.deltaY > 0 ? 1.3 : 0.77;
      c.range = [mid + (x1 - mid) * r, mid + (x2 - mid) * r];
      c.render();
    };
    c.onpointerdown = (e) => {
      if (c.bounds) {
        c.down = [e.clientX, ...c.bounds];
        c.setPointerCapture(e.pointerId);
      }
    };
    c.onpointermove = (e) => {
      if (c.down) {
        let [x, l, h] = c.down,
          d = ((x - e.clientX) * (h - l)) / (c.clientWidth - 120);
        c.range = [l + d, h + d];
        c.render();
      }
    };
    c.onlostpointercapture = () => (c.down = null);
  }
  const c = el.firstChild,
    w = c.clientWidth,
    h = c.clientHeight,
    r = window.devicePixelRatio || 1;
  if (c.width !== Math.round(w * r) || c.height !== Math.round(h * r)) {
    c.width = Math.round(w * r);
    c.height = Math.round(h * r);
  }
  const ctx = c.getContext("2d");
  const lines = series.map((s, i) => ({
    ...s,
    color: s.color || palette[i % 8],
    data: project(s.data, kind),
  }));
  const xs = lines.filter((s) => s.data.length);
  const epoch = kind === "Trace" && xs.length && xs[0].data[0][0] > 1e9;
  if (c.kind !== kind) c.range = null;
  c.kind = kind;
  c.render = () => {
    ctx.setTransform(r, 0, 0, r, 0, 0);
    ctx.fillStyle = "#0d141e";
    ctx.fillRect(0, 0, w, h);
    ctx.font = "11px Menlo,Consolas,monospace";
    const label = (x, y, text, color = "#91a4b9", align = "left") => {
      ctx.fillStyle = color;
      ctx.textAlign = align;
      ctx.fillText(text, x, y);
    };
    let l = 94,
      b = w - 26,
      t = compact ? 16 : 32,
      f = h - 27;
    if (!xs.length)
      return label(
        l,
        h / 2,
        kind === "Trace"
          ? "Waiting for numeric samples"
          : "Need more uniformly spaced samples (within 10%)",
      );
    let [x1, x2] = c.range || [
      Math.min(...xs.map((s) => s.data[0][0])),
      Math.max(...xs.map((s) => s.data.at(-1)[0])),
    ];
    if (x1 === x2) x2 = x1 + 1;
    c.bounds = [x1, x2];
    const x = (v) => l + ((v - x1) / (x2 - x1)) * (b - l);
    let lo = Infinity,
      hi = -Infinity;
    for (let s of xs)
      for (let [a, v] of s.data)
        if (a >= x1 && a <= x2) {
          lo = Math.min(lo, v);
          hi = Math.max(hi, v);
        }
    if (lo === Infinity)
      return label(l, h / 2, "Outside trace. Double click to reset.");
    const pad = (hi - lo || Math.abs(hi) * 0.02 || 1) * 0.09;
    lo -= pad;
    hi += pad;
    const y = (v) => f - ((v - lo) / (hi - lo)) * (f - t);
    function stroke(x1, y1, x2, y2, color = "#233243") {
      ctx.strokeStyle = color;
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.moveTo(x1, y1);
      ctx.lineTo(x2, y2);
      ctx.stroke();
    }
    const axis =
      kind === "Spectrum"
        ? "Hz"
        : kind === "Trace"
          ? "s"
          : ["Histogram", "CDF"].includes(kind)
            ? unit
            : "s τ";
    const time = (v) =>
      epoch
        ? new Date(v * 1000).toISOString().slice(11, x2 - x1 < 10 ? 23 : 19)
        : fmt(v);
    const ny = compact ? 3 : 6,
      nx = Math.max(2, Math.floor((b - l) / 122));
    for (let i = 0; i <= ny; i++) {
      const p = t + ((f - t) * i) / ny;
      stroke(l, p, b, p);
      label(l - 11, p + 4, fmt(hi - ((hi - lo) * i) / ny), undefined, "right");
    }
    for (let i = 0; i <= nx; i++) {
      const p = l + ((b - l) * i) / nx;
      stroke(p, t, p, f);
      label(p, f + 18, time(x1 + ((x2 - x1) * i) / nx), undefined, "center");
    }
    label(12, f + 18, epoch ? "UTC" : axis);
    if (!compact)
      label(
        12,
        17,
        {
          Histogram: "Count",
          CDF: "%",
          ADEV: "σy",
          MDEV: "Mod σy",
          HDEV: "H σy",
          TDEV: "ns",
          MTIE: "ns",
        }[kind] ?? unit,
      );
    ctx.save();
    ctx.beginPath();
    ctx.rect(l, t, b - l, f - t);
    ctx.clip();
    if (kind === "Trace") {
      ctx.fillStyle = "#f4bb6817";
      let start;
      for (let [a, , state] of xs[0].data) {
        if (/hold/i.test(state)) {
          start ??= a;
        } else if (start != null) {
          ctx.fillRect(x(start), t, x(a) - x(start), f - t);
          start = null;
        }
      }
      if (start != null) ctx.fillRect(x(start), t, b - x(start), f - t);
    }
    if (lo < 0 && hi > 0) stroke(l, y(0), b, y(0), "#465972");
    for (const s of xs) {
      ctx.beginPath();
      ctx.lineWidth = 1.6;
      ctx.strokeStyle = ctx.fillStyle = s.color;
      s.data.forEach(([a, v]) => {
        if (kind === "Histogram") {
          ctx.globalAlpha = 0.6;
          ctx.fillRect(
            x(a) - (0.45 * (b - l)) / 40,
            y(v),
            (0.9 * (b - l)) / 40,
            y(0) - y(v),
          );
        } else {
          ctx.lineTo(x(a), y(v));
          if (s.data.length < 40) ctx.fillRect(x(a) - 2, y(v) - 2, 4, 4);
        }
      });
      ctx.stroke();
      ctx.globalAlpha = 1;
    }
    ctx.restore();
    if (c.mx >= l && c.mx <= b) {
      stroke(c.mx, t, c.mx, f, "#98b0c5");
      const entries = xs.map((s) => {
        let v = s.data.reduce((a, p) =>
          Math.abs(x(p[0]) - c.mx) < Math.abs(x(a[0]) - c.mx) ? p : a,
        );
        return [
          s.color,
          String(s.name).slice(0, 22) + "  " + fmt(v[1]),
          time(v[0]),
        ];
      });
      const left = c.mx + 285 > b ? c.mx - 282 : c.mx + 8;
      ctx.fillStyle = "#172432f7";
      ctx.fillRect(left, 4, 274, 26 + 16 * entries.length);
      label(left + 8, 20, entries[0][2]);
      entries.forEach(([color, v], i) =>
        label(left + 8, 36 + i * 16, v, color),
      );
    }
  };
  c.render();
}
export const points = (rows, key) =>
  rows
    .filter((r) => Number.isFinite(r[key]) && Number.isFinite(r.t))
    .map((r) => [r.t / 1000, r[key], r.state]);
export function table(rows) {
  if (!rows.length) return "";
  const keys = Object.keys(rows[0]);
  return (
    "<table><thead><tr>" +
    keys.map((k) => "<th>" + esc(k) + "</th>").join("") +
    "</tr></thead><tbody>" +
    rows
      .map(
        (row) =>
          "<tr>" +
          keys
            .map(
              (k) =>
                "<td>" +
                esc(typeof row[k] === "number" ? fmt(row[k]) : row[k]) +
                "</td>",
            )
            .join("") +
          "</tr>",
      )
      .join("") +
    "</tbody></table>"
  );
}
