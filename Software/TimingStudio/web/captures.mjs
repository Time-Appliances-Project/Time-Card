import { exchange } from "./metrology.mjs";
const require = (valid, msg) => {
  if (!valid) throw Error(msg);
};
const ns = 1000000000n;

export function ingest(data) {
  const datasets = Array.isArray(data) ? data : [data];
  const groups = datasets[0]?.rows ? datasets : [{ rows: datasets }];
  require(groups.length &&
    groups.length <= 64, "Use 1 to 64 channels per capture.");
  let size = 0;
  return groups.map((group) => {
    require(Array.isArray(group.rows) &&
      group.rows.length > 0 &&
      (size += group.rows.length) <= 300000, "Invalid or oversized capture.");
    const raw = group.rows;
    let kind = group.kind || "Import",
      rows;
    if (raw[0].t1_ns != null) {
      rows = raw.map(exchange);
      kind = "Two-way";
    } else if (raw[0].rise_ns != null) {
      kind = "Pulse";
      const edges = raw.map((r) => {
        require([r.rise_ns, r.fall_ns].every(
          (x) =>
            Number.isSafeInteger(x) ||
            (typeof x === "string" && /^\d{1,25}$/.test(x)),
        ), "Provide rising and falling edges in integer ns.");
        return [BigInt(r.rise_ns), BigInt(r.fall_ns)];
      });
      rows = edges.slice(1).map(([next], i) => {
        const [rise, fall] = edges[i],
          period = Number(next - rise),
          pulse = Number(fall - rise);
        require(period > pulse &&
          pulse > 0 &&
          Number.isSafeInteger(period), "Check pulse edge order.");
        return {
          t: Number(rise - edges[0][0]) / 1e6,
          rate: 1e9 / period,
          pulse,
          duty: (100 * pulse) / period,
        };
      });
    } else
      rows = raw.map((v) => {
        const t =
          v.t ?? v.epochMs ?? (v.time_s != null ? v.time_s * 1000 : undefined);
        const offset = v.offset ?? v.te_ns ?? v.tie_ns ?? v.phase;
        const r = { t };
        for (const [k, x] of Object.entries({
          offset,
          f: v.f,
          r: v.r,
          delay: v.delay,
          ql: v.ql,
          bracket: v.bracket,
          rate: v.rate ?? v.frequency_hz,
          iat: v.iat,
          missing: v.missing,
          pulse: v.pulse,
          duty: v.duty,
        })) {
          if (x != null && x !== "") {
            require(Number.isFinite(x), "Non-numeric " + k);
            r[k] = x;
          }
        }
        if (r.ql != null)
          require(Number.isInteger(r.ql) &&
            r.ql >= 0 &&
            r.ql <= 15, "Expected a 4-bit QL code.");
        return r;
      });
    require(rows.length >= 2 &&
      rows.every(
        (r, i) =>
          Number.isFinite(r.t) &&
          Math.abs(r.t) < 8.64e15 &&
          (!i || r.t > rows[i - 1].t),
      ), "Need two or more samples with increasing t (ms) or time_s.");
    require(rows.some(
      (v) => Object.keys(v).length > 1,
    ), "No recognized measurements.");
    return { kind: String(kind), name: group.name, rows };
  });
}

// Classic Ethernet PCAP. Capture time is the monitor clock, never an inferred slave timestamp.
export function decodeCapture(buffer) {
  const p = new DataView(buffer),
    magic = p.getUint32(0);
  const le = [0xd4c3b2a1, 0x4d3cb2a1].includes(magic),
    nano = [0xa1b23c4d, 0x4d3cb2a1].includes(magic);
  require((le || nano || magic === 0xa1b2c3d4) &&
    p.getUint32(20, le) ===
      1, "Use classic Ethernet PCAP (microsecond or nanosecond).");
  const results = new Map(),
    pending = new Map();
  let skipped = 0,
    count = 0;
  function add(name, t, fields) {
    if (!results.has(name)) {
      require(results.size <
        64, "More than 64 flows. Filter the capture first.");
      results.set(name, { name, kind: "PCAP", rows: [] });
    }
    const rows = results.get(name).rows;
    const v = { t: Number(t) / 1e6, ...fields };
    if (rows.length && v.t <= rows.at(-1).t) {
      skipped++;
      return;
    }
    if (rows.length) v.iat = v.t - rows.at(-1).t;
    if (v.sequence != null && rows.length) {
      const advance = (v.sequence - rows.at(-1).sequence + 65536) % 65536;
      v.missing = advance > 0 && advance < 32768 ? advance - 1 : 0;
    }
    rows.push(v);
  }
  for (let at = 24; at < p.byteLength;) {
    require(++count <= 250000 &&
      at + 16 <= p.byteLength, "Large or truncated PCAP.");
    const t =
      BigInt(p.getUint32(at, le)) * ns +
      BigInt(p.getUint32(at + 4, le)) * (nano ? 1n : 1000n);
    const size = p.getUint32(at + 8, le);
    at += 16;
    require(at + size <= p.byteLength, "Truncated frame.");
    const v = new DataView(buffer, at, size);
    at += size;
    if (size < 14) {
      skipped++;
      continue;
    }
    const b = (i) => v.getUint8(i),
      u = (i) => v.getUint16(i),
      id = (i, n) =>
        [...new Uint8Array(buffer, v.byteOffset + i, n)]
          .map((x) => x.toString(16).padStart(2, "0"))
          .join(":");
    let k = 14,
      type = u(12),
      port = 0,
      src = id(6, 6),
      end = size;
    while ([0x8100, 0x88a8].includes(type) && k + 4 <= size) {
      type = u(k + 2);
      k += 4;
    }
    if (
      type === 0x8809 &&
      k + 14 <= size &&
      b(k) === 10 &&
      id(k + 1, 3) === "00:19:a7" &&
      u(k + 4) === 1 &&
      b(k + 6) >> 4 === 1 &&
      b(k + 10) === 1 &&
      u(k + 11) === 4
    ) {
      add("ESMC · " + src, t, { ql: b(k + 13) & 15, event: !!(b(k + 6) & 8) });
      continue;
    }
    if (type === 0x0800 || type === 0x86dd) {
      if (type === 0x0800) {
        if (
          k + 20 > size ||
          b(k + 9) !== 17 ||
          u(k + 6) & 0x3fff ||
          (b(k) & 15) < 5
        )
          continue;
        end = Math.min(size, k + u(k + 2));
        src = [b(k + 12), b(k + 13), b(k + 14), b(k + 15)].join(".");
        k += (b(k) & 15) * 4;
      } else {
        if (k + 40 > size || b(k + 6) !== 17) continue;
        end = Math.min(size, k + 40 + u(k + 4));
        src = id(k + 8, 16);
        k += 40;
      }
      if (k + 8 > end) continue;
      port = u(k);
      const dest = u(k + 2);
      end = Math.min(end, k + u(k + 4));
      k += 8;
      if (port === 123 && k + 48 <= end && (b(k) & 7) === 4) {
        if (b(k) >> 6 === 3 || !b(k + 1) || b(k + 1) >= 16) {
          skipped++;
          continue;
        }
        // NTP era nearest the monitor timestamp.
        const stamp = (i) => {
          const epoch = 2208988800n,
            period = 4294967296n;
          const seconds = BigInt(v.getUint32(i));
          const era = (t / ns + epoch - seconds + period / 2n) / period;
          return (
            (seconds + period * era - epoch) * ns +
            (BigInt(v.getUint32(i + 4)) * ns + period / 2n) / period
          ).toString();
        };
        if (![24, 32, 40].every((i) => v.getBigUint64(k + i) !== 0n)) {
          skipped++;
          continue;
        }
        try {
          const x = exchange({
            t1_ns: stamp(k + 24),
            t2_ns: stamp(k + 32),
            t3_ns: stamp(k + 40),
            t4_ns: String(t),
          });
          add(`NTP · ${src} · port ${dest}`, t, {
            ...x,
            t: Number(t) / 1e6,
            stratum: b(k + 1),
          });
        } catch {
          skipped++;
        }
        continue;
      }
      if (![319, 320].includes(dest) && ![319, 320].includes(port)) continue;
    } else if (type !== 0x88f7) continue;
    if (
      k + 44 > end ||
      (b(k + 1) & 15) !== 2 ||
      u(k + 2) < 44 ||
      k + u(k + 2) > end
    )
      continue;
    const msg = b(k) & 15,
      sequence = u(k + 30),
      group = `PTP d${b(k + 4)} · ${id(k + 20, 10)}`;
    if (![0, 8].includes(msg)) continue;
    const token = group + "/" + sequence,
      correction = Number(v.getBigInt64(k + 8)) / 65536;
    if (msg === 0 && b(k + 6) & 2) {
      pending.set(token, { t, correction });
      continue;
    }
    const sync = msg === 8 ? pending.get(token) : { t, correction: 0 };
    pending.delete(token);
    if (!sync || v.getUint32(k + 40) >= 1e9) {
      skipped++;
      continue;
    }
    const origin =
      (BigInt(u(k + 34)) * 4294967296n + BigInt(v.getUint32(k + 36))) * ns +
      BigInt(v.getUint32(k + 40));
    const delta = Number(sync.t - origin);
    if (!origin || !Number.isSafeInteger(delta)) {
      skipped++;
      continue;
    }
    add(group, sync.t, { sequence, f: delta - correction - sync.correction });
  }
  const groups = [...results.values()].filter((x) => x.rows.length > 1);
  require(groups.length, "No repeated valid PTP Sync, ESMC or NTP replies. Check timestamps and capture location.");
  return { groups, count, skipped: skipped + pending.size };
}
