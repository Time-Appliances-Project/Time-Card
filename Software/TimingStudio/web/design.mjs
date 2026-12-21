import {
  $,
  all,
  on,
  note,
  esc,
  fields,
  options,
  read,
  fmt,
  json,
  file,
  register,
  feeds,
  push,
  nav,
} from "./ui.mjs";
import { Engine, library, compile } from "./blocks.mjs";
import { draw, points } from "./plots.mjs";
import { log } from "./records.mjs";
const groups = {
  Sources: ["#65e4bf", "∿"],
  Math: ["#8ebaff", "ƒ"],
  Timing: ["#ffc279", "τ"],
  Filters: ["#c59afa", "≈"],
  Statistics: ["#89dafa", "σ"],
  Logic: ["#ff9eae", "&"],
  Servo: ["#d6db78", "↻"],
  Outputs: ["#59decf", "↗"],
};
const color = (n) => groups[library[n.type].group][0];
const templates = {
  "Oscillator stability": [
    ["Oscillator", 0, 1, [], {}, "Raw phase · ns"],
    ["Low pass", 1, 0, [1], { tau: 0.55 }, "Smoothed phase"],
    ["Scope", 2, 0, [2], {}, "Phase scope"],
    ["Subtract", 2, 1, [1, 2], {}, "Residual jitter"],
    ["RMS", 3, 1, [4], { window: 40 }, "Jitter RMS · ns"],
    ["CSV logger", 3, 2, [8], { every: 5 }, "Frequency log"],
    ["Frequency error", 1, 2, [1], {}, "Frequency · ppb"],
    ["Mean", 2, 2, [7], { window: 60 }, "Mean frequency"],
    ["JSONL logger", 3, 0, [3]],
  ],
  "Live phase monitor": [
    ["Measurement", 0, 0, [], { field: "offset" }, "Offset · ns"],
    ["Remove trend", 1, 0, [1]],
    ["Standard deviation", 2, 0, [2]],
    ["Scope", 3, 0, [3]],
    ["Frequency error", 1, 1, [1]],
    ["Mean", 2, 1, [5]],
    ["JSONL logger", 3, 1, [6]],
    ["CSV logger", 1, 2, [1]],
    ["Alarm", 2, 2, [2], { absoluteLimit: 500 }],
  ],
  "PTP path asymmetry": [
    ["Sine", 0, 0, [], { bias: 600 }, "Forward · ns"],
    ["Sine", 0, 1, [], { bias: 560, phase: 0.4 }, "Return · ns"],
    ["PTP offset", 1, 0, [1, 2]],
    ["PTP delay", 1, 1, [1, 2]],
    ["PI controller", 2, 0, [3]],
    ["Kalman smoother", 2, 1, [4]],
    ["Scope", 3, 0, [5]],
    ["CSV logger", 3, 1, [6]],
  ],
  "Triggered capture": [
    ["Oscillator", 0, 0],
    ["Burst", 0, 1],
    ["Add", 1, 0, [1, 2]],
    ["Threshold", 2, 1, [3]],
    ["Pulse stretch", 2, 2, [4]],
    ["Triggered recorder", 3, 0, [3, 5]],
    ["Event logger", 3, 1, [4]],
    ["Counter", 3, 2, [4]],
  ],
  "Noise spectrum": [
    ["Chirp", 0, 0],
    ["White noise", 0, 1, [], { sigma: 0.1 }],
    ["Add", 1, 0, [1, 2]],
    ["Notch", 2, 0, [3]],
    ["Spectrum", 3, 0, [4]],
    ["Histogram", 2, 1, [2]],
    ["P99", 3, 1, [2]],
  ],
  "I/Q amplitude": [
    ["Sine", 0, 0],
    ["Sine", 0, 1, [], { phase: 0.25 }],
    ["Formula", 1, 0, [1, 2]],
    ["Atan2", 1, 1, [2, 1]],
    ["Degrees", 2, 1, [4]],
    ["Scope", 2, 0, [3]],
    ["Unwrap phase", 3, 1, [5], { period: 360 }],
  ],
  "Servo sandbox": [
    ["Oscillator", 0, 1],
    ["PI controller", 1, 0, [1]],
    ["LinReg controller", 1, 1, [1]],
    ["Kalman smoother", 1, 2, [1]],
    ["Subtract", 2, 0, [2, 3]],
    ["RMS", 3, 0, [5]],
    ["Scope", 2, 2, [4]],
  ],
  "Allan stability": [
    ["Oscillator", 0, 0],
    ["Hampel", 1, 0, [1]],
    ["Allan deviation", 2, 0, [2]],
    ["Hadamard deviation", 2, 1, [2]],
    ["Summary logger", 3, 1, [4]],
    ["Scope", 3, 0, [3]],
  ],
  "Two-clock residual": [
    ["Measurement", 0, 0],
    ["Trace tap", 0, 1],
    ["Subtract", 1, 0, [1, 2]],
    ["Hampel", 2, 0, [3]],
    ["Scope", 3, 0, [4]],
    ["Correlation", 1, 1, [1, 2]],
    ["Interval logger", 2, 1, [5]],
  ],
  Blank: [],
};
let nodes = [],
  selected,
  dx = 0,
  dy = 0,
  z = 1,
  engine,
  run = false,
  cursor = 0,
  previous,
  pending,
  drag,
  output,
  history = [],
  future = [],
  runId;
const map = $("#map"),
  feed = $("#feed"),
  title = $("#title"),
  find = (id) => nodes.find((n) => n.id === id),
  current = () => find(selected);
const hint = "Drag blocks · Connect output to input · Click a wire to remove";
function template(name) {
  return templates[name].map(
    ([type, x, y, ins = [], params = {}, n = type], i) => ({
      type,
      name: n,
      x: x * 248,
      y: y * 138,
      p: { ...library[type].defaults, ...params },
      in: ins.map((j) => "b" + j),
      id: "b" + (i + 1),
    }),
  );
}
function documentData() {
  return { version: 1, title: title.value, nodes };
}
function snapshot() {
  return JSON.stringify(documentData());
}
function persist() {
  try {
    localStorage.setItem("studio-draft", snapshot());
  } catch {
    note("Save a file to keep your design");
  }
}
function bookmark(before) {
  history.push(before);
  if (history.length > 80) history.shift();
  future = [];
  persist();
}
function restore(data) {
  if (data.version !== 1 || typeof data.title !== "string")
    throw Error("Unknown design format");
  compile(data.nodes);
  nodes = data.nodes;
  title.value = data.title.slice(0, 72);
  selected = (
    nodes.find((n) => n.type === "Scope" || n.type === "Spectrum") || nodes[0]
  )?.id;
  reset();
  fit();
  persist();
}
function edit(f) {
  const before = snapshot();
  try {
    f();
    compile(nodes);
  } catch (e) {
    nodes = JSON.parse(before).nodes;
    render();
    throw e;
  }
  bookmark(before);
  reset();
}
function rewind(stack, other) {
  if (stack.length) {
    other.push(snapshot());
    restore(JSON.parse(stack.pop()));
  }
}
function transform() {
  $("#paper").style.transform = `translate(${dx}px,${dy}px) scale(${z})`;
  map.style.backgroundSize = 20 * z + "px " + 20 * z + "px";
  map.style.backgroundPosition = dx + "px " + dy + "px";
  $("#zoom").textContent = Math.round(z * 100) + "%";
}
export function fit() {
  if (!map.clientWidth) return;
  const xs = nodes.map((n) => n.x),
    ys = nodes.map((n) => n.y);
  if (!nodes.length) {
    dx = dy = 28;
    z = 1;
    return transform();
  }
  const left = Math.min(...xs),
    top = Math.min(...ys),
    w = Math.max(...xs) - left + 176,
    h = Math.max(...ys) - top + 92;
  z = Math.max(
    0.15,
    Math.min(1.25, (map.clientWidth - 70) / w, (map.clientHeight - 72) / h),
  );
  dx = (map.clientWidth - w * z) / 2 - left * z;
  dy = (map.clientHeight - h * z - 28) / 2 - top * z;
  transform();
}
function zoom(f, x = map.clientWidth / 2, y = map.clientHeight / 2) {
  let scale = Math.min(2.4, Math.max(0.15, z * f));
  dx = x - ((x - dx) * scale) / z;
  dy = y - ((y - dy) * scale) / z;
  z = scale;
  transform();
}
function catalog() {
  const q = $("#search").value.trim().toLowerCase();
  $("#catalog").innerHTML = Object.entries(groups)
    .map(([group, [color, icon]]) => {
      const list = Object.keys(library).filter(
        (t) =>
          library[t].group === group &&
          (t + " " + group).toLowerCase().includes(q),
      );
      return list.length
        ? `<details ${q || group === "Sources" ? "open" : ""}><summary>${group} · ${list.length}</summary>${list.map((t) => `<button draggable="true" style="--color:${color}" data-icon="${icon}" data-type="${t}">${t}</button>`).join("")}</details>`
        : "";
    })
    .join("");
}
function add(type, x, y, copy) {
  const d = library[type];
  if (!d) return;
  let id = "b" + (1 + Math.max(0, ...nodes.map((n) => +n.id.slice(1))));
  edit(() => {
    nodes.push({
      id,
      type,
      x: Math.round(x),
      y: Math.round(y),
      name: copy?.name || type,
      p: { ...(copy?.p || d.defaults) },
      in: copy ? [...copy.in] : d.ports.map(() => null),
    });
    selected = id;
  });
}
function wires() {
  $("#wires").innerHTML = nodes
    .flatMap((n) =>
      n.in.map((id, i) => {
        const src = find(id);
        if (!src) return "";
        const a = src.x + 176,
          b = src.y + 46,
          c = n.x,
          d = n.y + (92 * (i + 1)) / (n.in.length + 1),
          bend = Math.max(38, Math.abs(c - a) * 0.45);
        return `<path data-to="${n.id}" data-port="${i}" stroke="${color(src)}" d="M${a} ${b} C${a + bend} ${b},${c - bend} ${d},${c} ${d}"/>`;
      }),
    )
    .join("");
}
function inspect() {
  const n = current(),
    el = $("#inspector");
  if (!n) {
    el.innerHTML =
      '<p class="note">Add a block from the library. Connect an output on the right to an input on the left. The graph processes signals locally.</p>';
    return;
  }
  const d = library[n.type];
  el.innerHTML = `<h2 style="color:${color(n)}">${n.type}</h2><small>${d.group} · ${n.id}</small><div id="reading" class="value"></div>
 <form id="props"><label>Label<input required maxlength="72" id="label" value="${esc(n.name)}"></label><div id="params">${fields(n.type === "Trace tap" ? { ...d.defaults, source: ["Second recording", "", { "": "Choose source", ...Object.fromEntries([...feeds].filter(([k]) => k !== "graph").map(([k, v]) => [k, v.name])) }] } : d.defaults, n.p)}</div>
 ${d.ports.map((port, i) => `<label>Input · ${port}<select class="wire">${options({ "": "Disconnected", ...Object.fromEntries(nodes.filter((x) => x !== n).map((x) => [x.id, x.id + " · " + x.name])) }, n.in[i])}</select></label>`).join("")}
 <div class="row"><button class="primary full">Apply changes</button></div></form>
 <div class="row"><button id="duplicate">Duplicate</button><button class="danger" id="delete">Remove</button></div>
 <p class="note">${n.type === "Trace tap" ? "Pick a primary recording above. Uses the latest second-source sample at or before each primary timestamp, subject to the age limit." : n.type === "Measurement" ? "Use a numeric field from the selected recording or live source, such as offset, delay or freq." : n.type === "Formula" ? "Inputs x and y, time t, pi, + - * / % ^ and functions such as abs(), sin(), sqrt() and log10()." : d.group === "Outputs" ? "Open Analyze to explore a plot. Logger and alarm events appear in Logbook." : "Editing restarts signal processing. Graph outputs never steer hardware."}</p>`;
  on(
    "#props",
    (e) => {
      e.preventDefault();
      edit(() => {
        n.name = $("#label").value;
        n.p = read("#params");
        n.in = all(".wire").map((s) => s.value || null);
      });
    },
    "submit",
  );
  on("#duplicate", () => add(n.type, n.x + 40, n.y + 104, n));
  on("#delete", remove);
}
function remove() {
  if (!current()) return;
  edit(() => {
    nodes = nodes.filter((n) => n.id !== selected);
    nodes.forEach((n) => (n.in = n.in.map((x) => (x === selected ? null : x))));
    selected = nodes[0]?.id;
  });
}
function render() {
  pending = null;
  $("#hint").textContent = hint;
  $("#nodes").innerHTML = nodes
    .map(
      (
        n,
      ) => `<div id="${n.id}" class="node ${selected === n.id ? "sel" : ""}" style="--color:${color(n)};left:${n.x}px;top:${n.y}px;height:92px">
 <span class="label">${library[n.type].group} / ${n.type}</span><strong>${esc(n.name)}</strong><span class="val"></span><svg viewBox="0 0 51 23" class="spark"><polyline fill="none" stroke="${color(n)}" stroke-width="1.5"/></svg>
 ${library[n.type].ports.map((k, i) => `<button class="port in" title="Connect ${k}" data-in="${i}" style="top:${(100 * (i + 1)) / (n.in.length + 1)}%"></button>`).join("")}
 <button class="port out" title="Wire output"></button></div>`,
    )
    .join("");
  wires();
  inspect();
  paint();
}
function running(value) {
  run = value;
  $("#run").textContent = run ? "Ⅱ Pause" : "▶ Run";
}
function reset() {
  running(false);
  engine = new Engine(nodes, (e) =>
    log({
      ...e,
      session: runId,
      source: feed.selectedOptions[0]?.text,
      design: title.value,
    }),
  );
  engine.tap = (p, row) => {
    const rows = feeds.get(p.source)?.rows;
    if (!row || !rows || p.source === "graph") return;
    let i = 0,
      j = rows.length;
    while (i < j) {
      let k = (i + j) >> 1;
      if (rows[k].t <= row.t) i = k + 1;
      else j = k;
    }
    const latest = rows[i - 1];
    if (latest && row.t - latest.t <= p.maxAgeMs) return latest[p.field];
  };
  previous = null;
  cursor = 0;
  runId = crypto.randomUUID();
  output = register("graph", title.value, "Design");
  output.keys = Object.fromEntries(nodes.map((n) => [n.id, n.name]));
  render();
}
function tick() {
  let row,
    dt = 0.05;
  if (feed.value) {
    const d = feeds.get(feed.value);
    if (!d) return running(false);
    let i = 0,
      j = d.rows.length;
    while (i < j) {
      const k = (i + j) >> 1;
      if (d.rows[k].seq <= cursor) i = k + 1;
      else j = k;
    }
    row = d.rows[i];
    if (!row) {
      if (!d.active) running(false);
      return;
    }
    if (cursor && row.seq > cursor + 1)
      log({
        event: "Gap",
        name: title.value,
        value: row.seq - cursor - 1,
        session: runId,
      });
    cursor = row.seq;
    if (previous != null) dt = Math.max(0.000001, (row.t - previous) / 1000);
    else if (d.rows.length > 1)
      dt = Math.max(0.000001, (d.rows[1].t - d.rows[0].t) / 1000);
    previous = row.t;
  }
  const t = row?.t ?? engine.time * 1000;
  const values = engine.step(dt, row);
  push(
    output,
    { seq: engine.i, t, ...Object.fromEntries(values) },
    Math.max(
      1000,
      Math.min(20000, Math.floor(350000 / Math.max(1, nodes.length))),
    ),
  );
}
export function paint() {
  if (!map.clientWidth || !engine) return;
  $("#undo").disabled = !history.length;
  $("#redo").disabled = !future.length;
  for (const n of nodes) {
    const el = $("#" + n.id),
      v = engine.values.get(n.id),
      err = engine.errors.get(n.id);
    el.title = err || n.name;
    el.querySelector(".val").textContent = fmt(v).slice(0, 9);
    const a = output.rows
        .slice(-40)
        .map((r) => r[n.id])
        .filter(Number.isFinite),
      min = Math.min(...a),
      range = Math.max(...a) - min || 1;
    el.querySelector("polyline").setAttribute(
      "points",
      a
        .map((v, i) =>
          [
            (i * 51) / Math.max(1, a.length - 1),
            21 - ((v - min) / range) * 19,
          ].join(","),
        )
        .join(" "),
    );
  }
  const n = current(),
    kind = ["Spectrum", "Histogram"].includes(n?.type) ? n.type : "Trace";
  if (n)
    $("#reading").textContent =
      engine.errors.get(selected) || fmt(engine.values.get(selected));
  $("#scopeName").textContent = n?.name || "Scope";
  $("#clock").textContent =
    `${feed.value ? "Source" : "Synthetic · 20 Hz"}  /  ${engine.i} samples  /  ${engine.time.toFixed(2)} s`;
  draw(
    "#mini",
    n
      ? [
          {
            name: n.name,
            data: points(output.rows.slice(-1200), selected),
            color: color(n),
          },
        ]
      : [],
    kind,
    "",
    true,
  );
}
function sources() {
  const v = feed.value;
  feed.innerHTML = options(
    {
      "": "Synthetic · 20 Hz",
      ...Object.fromEntries(
        [...feeds]
          .filter(([k]) => k !== "graph")
          .map(([k, d]) => [k, d.kind + " · " + d.name]),
      ),
    },
    v,
  );
  if (v && !feed.value) reset();
}
export function monitor(id, key) {
  if (!feeds.has(id) || id === "graph") return;
  bookmark(snapshot());
  feed.value = id;
  restore({
    title: "Live phase monitor",
    nodes: template("Live phase monitor"),
    version: 1,
  });
  if (key) {
    nodes[0].p.field = key;
    reset();
    persist();
  }
  running(true);
}
export function initDesign() {
  $("#count").textContent = Object.keys(library).length;
  catalog();
  on("#search", catalog, "input");
  $("#preset").innerHTML = options(Object.keys(templates));
  window.addEventListener("sources", sources);
  sources();
  on("#new", () => {
    const name = $("#preset").value;
    bookmark(snapshot());
    restore({ version: 1, title: name, nodes: template(name) });
  });
  on(
    "#title",
    () => {
      output.name = title.value;
      persist();
    },
    "change",
  );
  on("#undo", () => rewind(history, future));
  on("#redo", () => rewind(future, history));
  on("#save", () => json(title.value, documentData()));
  on("#open", () =>
    file(".json", (txt) => {
      const data = JSON.parse(txt);
      bookmark(snapshot());
      restore(data);
    }),
  );
  on("#fit", fit);
  on("#plus", () => zoom(1.2));
  on("#minus", () => zoom(1 / 1.2));
  on("#feed", reset, "change");
  on("#reset", reset);
  on("#step", () => {
    running(false);
    tick();
    paint();
  });
  on("#run", () => running(!run));
  on("#expand", () =>
    nav(
      "charts",
      "graph",
      selected,
      ["Spectrum", "Histogram"].includes(current()?.type)
        ? current().type
        : "Trace",
    ),
  );
  on("#logbook", () => nav("logs"));
  on("#catalog", (e) => {
    const t = e.target.dataset.type;
    if (t)
      add(
        t,
        (map.clientWidth / 2 - dx) / z - 88,
        (map.clientHeight / 2 - dy) / z - 46,
      );
  });
  on(
    "#catalog",
    (e) =>
      e.dataTransfer.setData("application/x-studio", e.target.dataset.type),
    "dragstart",
  );
  map.ondragover = (e) => e.preventDefault();
  const local = (e) => [
    e.clientX - map.getBoundingClientRect().left,
    e.clientY - map.getBoundingClientRect().top,
  ];
  on(
    "#map",
    (e) => {
      e.preventDefault();
      const [x, y] = local(e);
      add(
        e.dataTransfer.getData("application/x-studio"),
        (x - dx) / z - 88,
        (y - dy) / z - 46,
      );
    },
    "drop",
  );
  map.onwheel = (e) => {
    e.preventDefault();
    zoom(Math.exp(-e.deltaY * 0.0015), ...local(e));
  };
  on(
    "#map",
    (e) => {
      if (e.button || e.target.closest(".mapfoot")) return;
      const el = e.target.closest(".node"),
        n = find(el?.id),
        p = e.target;
      if (p.dataset.to)
        return edit(() => (find(p.dataset.to).in[p.dataset.port] = null));
      if (p.classList.contains("out")) {
        pending = n.id;
        all(".hot").forEach((x) => x.classList.remove("hot"));
        p.classList.add("hot");
        $("#hint").textContent =
          "Choose an input for " + n.name + " · Esc to cancel";
        return;
      }
      if (p.classList.contains("in"))
        return edit(() => (n.in[p.dataset.in] = pending || null));
      if (pending) {
        pending = null;
        render();
        return;
      }
      if (n) {
        selected = n.id;
        all(".node").forEach((x) => x.classList.toggle("sel", x === el));
        inspect();
        paint();
      }
      drag = {
        n,
        el,
        x: e.clientX,
        y: e.clientY,
        left: n?.x ?? dx,
        top: n?.y ?? dy,
        before: snapshot(),
      };
      map.setPointerCapture(e.pointerId);
    },
    "pointerdown",
  );
  map.onpointermove = (e) => {
    if (!drag) return;
    const { n, el, x, y, left, top } = drag;
    if (n) {
      n.x = Math.round(left + (e.clientX - x) / z);
      n.y = Math.round(top + (e.clientY - y) / z);
      el.style.left = n.x + "px";
      el.style.top = n.y + "px";
      wires();
    } else {
      dx = left + e.clientX - x;
      dy = top + e.clientY - y;
      transform();
    }
  };
  map.onlostpointercapture = () => {
    if (drag?.n && drag.before !== snapshot()) bookmark(drag.before);
    drag = null;
  };
  window.addEventListener("keydown", (e) => {
    if (
      $("#design").hidden ||
      e.target.closest("input,button,select,textarea,dialog")
    )
      return;
    if (e.key === "Escape") render();
    if (e.key === "Delete" || e.key === "Backspace") remove();
    if ((e.ctrlKey || e.metaKey) && e.key === "z") {
      e.preventDefault();
      $(e.shiftKey ? "#redo" : "#undo").click();
    }
  });
  try {
    const data = JSON.parse(localStorage.getItem("studio-draft"));
    if (data) restore(data);
  } catch {
    note("Could not restore the last design");
  }
  if (!engine) {
    restore({
      version: 1,
      title: "Oscillator stability",
      nodes: template("Oscillator stability"),
    });
    for (let i = 0; i < 220; i++) tick();
    paint();
  }
  new ResizeObserver(() => {
    if (map.clientWidth) fit();
  }).observe(map);
  setInterval(() => {
    if (run) {
      for (let i = 0; i < (feed.value ? 10 : 1) && run; i++) tick();
      if (engine.i % 2 === 0 || !run || feed.value) paint();
    }
  }, 50);
}
