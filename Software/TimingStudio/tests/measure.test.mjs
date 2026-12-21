import test from "node:test";
import assert from "node:assert/strict";
import {
  analyze,
  assess,
  masks,
  wander,
  relative,
  exchange,
} from "../web/metrology.mjs";
import { ingest, decodeCapture } from "../web/captures.mjs";

test("overlapping estimators agree with direct finite sums at every octave", () => {
  const a = Array.from({ length: 123 }, (_, i) => ((17 * i) % 91) - 40);
  for (const { tau, mtie, tdev, matie, mafe } of wander(a, 0.5)) {
    const n = tau * 2;
    const seq = (k) => Array.from({ length: a.length - k + 1 }, (_, i) => i);
    const means = seq(n).map(
      (i) => a.slice(i, i + n).reduce((a, b) => a + b) / n,
    );
    assert.equal(
      mtie,
      Math.max(
        ...seq(n + 1).map((i) => {
          const w = a.slice(i, i + n + 1);
          return Math.max(...w) - Math.min(...w);
        }),
      ),
    );
    if (a.length >= 2 * n) {
      assert.equal(
        matie,
        Math.max(...seq(2 * n).map((i) => Math.abs(means[i + n] - means[i]))),
      );
      assert.equal(mafe, matie / tau);
    }
    if (a.length >= 3 * n) {
      const ds = seq(3 * n).map(
        (i) => (means[i + 2 * n] - 2 * means[i + n] + means[i]) ** 2,
      );
      assert.ok(
        Math.abs(
          tdev - Math.sqrt(ds.reduce((a, b) => a + b) / (6 * ds.length)),
        ) < 1e-10,
      );
    } else assert.equal(tdev, undefined);
  }
});
test("drift, bias, filters and missing intervals", () => {
  const data = Array.from({ length: 64 }, (_, i) => ({
    t: 500 * i,
    offset: 10 + i * 3,
  }));
  const { stats, series } = analyze(data, { bias: 10 });
  assert.equal(stats["Slope · ppb"], 6);
  assert.equal(series.te[0][1], 0);
  assert.ok(series.tdev.every((x) => x[1] === 0));
  assert.ok(series.mafe.every((x) => x[1] === 6));
  assert.ok(
    series.low.every(([t, v], i) => v + series.high[i][1] === series.te[i][1]),
  );
  data.splice(12, 1);
  assert.equal(analyze(data).series.tdev, undefined);
  assert.throws(() => analyze([data[0], data[0]]));
});
test("relative phase uses interpolation without extrapolation", () => {
  const ref = [
    { t: 5, offset: 7 },
    { t: 15, offset: 17 },
  ];
  assert.deepEqual(
    relative(
      [
        { t: 2, offset: 4 },
        { t: 10, offset: 15 },
        { t: 20, offset: 3 },
      ],
      ref,
    ),
    [{ t: 10, offset: 3 }],
  );
});
test("exchange arithmetic retains sub-microsecond offsets at current epoch", () => {
  const origin = 1789000000000000000n;
  const [t1_ns, t2_ns, t3_ns, t4_ns] = [0n, 5109n, 10000n, 14901n].map((x) =>
    String(origin + x),
  );
  const result = exchange({ t1_ns, t2_ns, t3_ns, t4_ns, cf_ns: 9, cr_ns: 1 });
  assert.equal(result.offset, 100);
  assert.equal(result.delay, 5000);
  assert.throws(() => exchange({ t1_ns: +t1_ns, t2_ns, t3_ns, t4_ns }));
});
test("selection uses independent directions and excludes partial windows", () => {
  const a = [
    [4, 6],
    [6, 2],
    [4, 4],
    [4, 6],
    [4, 4],
  ].map(([f, r], i) => ({ f, r, t: i * 1000, offset: (f - r) / 2 }));
  const compare = (selection) =>
    analyze(a, { window: 4, band: 0, percent: 25, selection }).series;
  assert.deepEqual(compare("fast").chosen, [[4, 1]]);
  assert.deepEqual(compare("band").fpp, [[4, 75]]);
  assert.deepEqual(compare("band").rpp, [[4, 25]]);
  assert.deepEqual(compare("cluster").chosen, [[4, -1]]);
  assert.deepEqual(analyze(a, { window: 10 }).series.chosen, undefined);
});
test("masks never grant a pass on missing or partial coverage", () => {
  const [curve] = masks("Lab,tdev,1,4\nLab,tdev,3,8");
  assert.equal(assess([], curve).status, "INCOMPLETE");
  assert.equal(assess([[2, 3]], curve).status, "INCOMPLETE");
  assert.equal(
    assess(
      [
        [1, 4],
        [2, 6],
        [3, 8],
      ],
      curve,
    ).status,
    "PASS",
  );
  const check = assess(
    [
      [1, 3],
      [2, 7],
      [3, 6],
    ],
    curve,
  );
  assert.equal(check.margin, -1);
  assert.equal(check.status, "FAIL");
  assert.throws(() => masks("Lab,tdev,1,1\nLab,tdev,1,2"));
});
test("pulse edge conversion retains periods and width", () => {
  const data = [0, 1, 2].map((i) => ({
    rise_ns: i * 1000,
    fall_ns: i * 1000 + 280,
  }));
  const { rows } = ingest(data)[0];
  assert.equal(rows[0].pulse, 280);
  assert.equal(rows[1].rate, 1e6);
  assert.equal(rows[1].duty, 28);
});
function capture(frames) {
  const h = Buffer.alloc(24);
  h.writeUInt32LE(0xa1b2c3d4);
  h.writeUInt32LE(1, 20);
  const buf = Buffer.concat([
    h,
    ...frames.flatMap(([sec, frame]) => {
      const hdr = Buffer.alloc(16);
      hdr.writeUInt32LE(sec);
      hdr.writeUInt32LE(frame.length, 8);
      hdr.writeUInt32LE(frame.length, 12);
      return [hdr, frame];
    }),
  ]);
  return buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
}
test("two-step Sync follows sequence and correction, one-step and ESMC decode", () => {
  function sync(msg, seq, two = false) {
    const f = Buffer.alloc(58);
    f.writeUInt16BE(0x88f7, 12);
    f[14] = msg;
    f[15] = 2;
    f.writeUInt16BE(44, 16);
    f[20] = two ? 2 : 0;
    f.writeUInt16BE(seq, 44);
    f.writeUInt32BE(seq - 1, 50);
    f.writeBigInt64BE(65536n, 22);
    return f;
  }
  const q = Buffer.alloc(32);
  q.writeUInt16BE(0x8809, 12);
  Buffer.from("0a0019a700011000000001000402", "hex").copy(q, 14);
  const e = Buffer.from(q);
  e[27] = 15;
  const { groups } = decodeCapture(
    capture([
      [5, sync(0, 5, true)],
      [5, sync(8, 5)],
      [6, sync(0, 6)],
      [7, q],
      [8, e],
    ]),
  );
  assert.equal(groups[0].rows[0].f, 999999998);
  assert.equal(groups[0].rows[1].f, 999999999);
  assert.equal(analyze(groups[1].rows).stats["QL changes"], 1);
  assert.throws(() => decodeCapture(new ArrayBuffer(0)));
});
test("client-side NTP reply decodes bidirectional timestamps", () => {
  const frames = [10, 11].map((t) => {
    const f = Buffer.alloc(90);
    f.writeUInt16BE(0x0800, 12);
    f[14] = 0x45;
    f.writeUInt16BE(76, 16);
    f[23] = 17;
    f.writeUInt16BE(123, 34);
    f.writeUInt16BE(56, 38);
    f[42] = 0x24;
    f[43] = 2;
    for (const [i, frac] of [0, 1, 3].entries()) {
      f.writeUInt32BE(2208988800 + t - 1, 66 + i * 8);
      f.writeUInt32BE(frac * 2 ** 30, 70 + i * 8);
    }
    return [t, f];
  });
  const { groups } = decodeCapture(capture(frames));
  assert.equal(groups[0].rows[0].offset, 0);
  assert.equal(groups[0].rows[1].delay, 250000000);
});
test("constant TE requires a full interval and FPP is a lower limit", () => {
  const input = Array.from({ length: 1001 }, (_, i) => ({
    t: i * 1000,
    offset: 49,
  }));
  assert.deepEqual(analyze(input).series.cte, [[1000, 49]]);
  assert.equal(analyze(input.slice(1)).series.cte, undefined);
  const c = {
    points: [
      [1, 30],
      [2, 30],
    ],
    minimum: true,
  };
  assert.equal(
    assess(
      [
        [1, 29],
        [2, 40],
      ],
      c,
    ).margin,
    -1,
  );
});
