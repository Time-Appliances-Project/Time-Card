import test from "node:test";
import assert from "node:assert/strict";
import { compile, library, Engine, expression } from "../web/blocks.mjs";
import { stability, spectrum, stats, project } from "../web/plots.mjs";
import { csv } from "../web/ui.mjs";
const node = (type, i, inputs = [], p = {}) => ({
  id: "b" + i,
  type,
  name: type,
  x: 0,
  y: 0,
  p: { ...library[type].defaults, ...p },
  in: inputs.map((x) => "b" + x),
});
test("every block has a runnable evaluator", () => {
  for (const [type, d] of Object.entries(library)) {
    const n = d.ports.length;
    const graph = new Engine([
      ...d.ports.map((_, i) => node("Constant", i, [], { value: 0.3 })),
      node(
        type,
        n,
        d.ports.map((_, i) => i),
      ),
    ]);
    graph.tap = () => 1;
    for (let i = 0; i < 12; i++) graph.step(0.05, { offset: 10 });
    const error = graph.errors.get("b" + n);
    if (error) assert.equal(error, "Outside numeric range", type);
  }
});
test("expression grammar, precedence, malformed and executable text", () => {
  assert.equal(
    expression("sqrt(x^2+y^2)+sin(pi/2)+2^3^2")({ x: 3, y: 4 }),
    518,
  );
  assert.equal(expression("-2^2")({}), -4);
  for (const s of [
    "this",
    "x.constructor",
    "foo()",
    "process.exit()",
    "sin(",
    ")",
    "1;2",
    "1 2",
    "0".repeat(300),
  ])
    assert.throws(() => expression(s));
});
test("invalid graph, untrusted types, loops and dangling inputs", () => {
  assert.throws(() => compile([node("Add", 1, [1, 1])]), /loop/);
  assert.throws(() => compile([node("Abs", 1, [4])]));
  assert.throws(() => compile([node("Abs", 1, [2]), node("Abs", 2, [1])]));
  assert.throws(() => compile([node("constructor", 1)]));
  assert.throws(() => compile([node("Constant", 1), node("Constant", 1)]));
  assert.throws(() =>
    compile([node("Mean", 1, [2], { window: -1 }), node("Time", 2)]),
  );
});
test("PTP two-way estimates and correlation", () => {
  const e = new Engine([
    node("Constant", 1, [], { value: 150 }),
    node("Constant", 2, [], { value: 50 }),
    node("PTP offset", 3, [1, 2]),
    node("PTP delay", 4, [1, 2]),
  ]);
  const v = e.step(1);
  assert.equal(v.get("b3"), 50);
  assert.equal(v.get("b4"), 100);
});
test("pre-trigger, gate, sample counters, summary logger and alarm recovery", () => {
  const events = [];
  const e = new Engine(
    [
      node("Sample", 1),
      node("Burst", 2, [], { start: 3, end: 4 }),
      node("Triggered recorder", 3, [1, 2], { before: 2, after: 2 }),
      node("Summary logger", 4, [1], { samples: 5 }),
      node("Alarm", 5, [2]),
      node("Gated logger", 6, [1, 2]),
    ],
    (r) => events.push(r),
  );
  for (let i = 0; i < 8; i++) e.step(1);
  assert.deepEqual(
    events.filter((x) => x.block === "b3").map((x) => x.sample),
    [1, 2, 3, 4, 5],
  );
  assert.deepEqual(
    events.filter((x) => x.block === "b5").map((x) => x.event),
    ["Alarm", "Clear"],
  );
  assert.equal(events.find((x) => x.event === "Summary").value, 2);
  assert.equal(events.filter((x) => x.event === "Gated logger").length, 1);
});
test("spectrum amplitude, Allan, Hadamard, MTIE, nonuniform rejection", () => {
  const a = Array.from(
    { length: 256 },
    (_, i) => 4 * Math.sin((2 * Math.PI * i) / 16),
  );
  const bins = spectrum(a, 1 / 256);
  assert.ok(Math.abs(bins[16][1] - 4) < 1e-10);
  const ramp = a.map((_, i) => i);
  for (const name of ["ADEV", "HDEV", "TDEV", "MDEV"])
    assert.ok(stability(ramp, 1, name).every(([, v]) => v === 0));
  assert.deepEqual(stability(ramp, 1, "MTIE")[3], [8, 8]);
  assert.deepEqual(
    project(
      a.map((v, i) => [i + (i > 80 ? 1 : 0), v]),
      "Spectrum",
    ),
    [],
  );
  assert.equal(stats([3, 4]).RMS, Math.sqrt(12.5));
});
test("CSV quotes and formula neutralization", () =>
  assert.equal(
    csv([{ v: '=HYPERLINK("x")', n: -2 }]),
    '"v","n"\r\n"\'=HYPERLINK(""x"")","-2"',
  ));
