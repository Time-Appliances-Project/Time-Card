import {
  $,
  all,
  on,
  esc,
  note,
  review,
  save,
  csv,
  json,
  file,
  fields,
  options,
  read,
  fmt,
  register,
  feeds,
  nav,
  palette,
  api,
  pretty,
} from "./ui.mjs";
import { draw, table, points, stats, plots } from "./plots.mjs";
const logs = [];
let dropped = 0,
  writer,
  writing = Promise.resolve(),
  queued = 0;
export function log(event) {
  const row = { recorded: new Date().toISOString(), ...event };
  logs.push(row);
  if (logs.length > 50000) {
    logs.splice(0, 1000);
    dropped += 1000;
  }
  if (writer) {
    const stream = writer;
    if (queued > 10000) {
      note("Disk capture stopped. Slow storage.");
      closeFile();
      return;
    }
    queued++;
    writing = writing
      .then(() => stream.write(JSON.stringify(row) + "\n"))
      .catch((e) => {
        if (writer === stream) {
          note(e);
          writer = null;
          $("#disk").textContent = "Record to disk";
        }
      })
      .finally(() => queued--);
  }
}
async function closeFile() {
  const old = writer;
  writer = null;
  $("#disk").disabled = true;
  try {
    await writing;
    await old?.close();
  } finally {
    $("#disk").disabled = false;
    $("#disk").textContent = "Record to disk";
  }
}
function filtered() {
  const q = $("#query").value.toLowerCase(),
    filter = $("#category").value;
  return logs.filter(
    (r) =>
      (!filter || r.event === filter) &&
      (!q || JSON.stringify(r).toLowerCase().includes(q)),
  );
}
function refreshLog() {
  const v = $("#category").value;
  $("#category").innerHTML = options(
    {
      "": "All events",
      ...Object.fromEntries(
        [...new Set(logs.map((r) => r.event))].map((k) => [k, k]),
      ),
    },
    v,
  );
  const a = filtered();
  $("#report").innerHTML = table(
    a
      .slice(-250)
      .reverse()
      .map((r) => ({
        Time: r.recorded,
        Source: r.name || r.source,
        Event: r.event,
        Sample: r.sample,
        Value: r.value ?? r.message,
      })),
  );
  $("#total").textContent =
    a.length +
    " matches · newest 250 visible · " +
    dropped +
    " rotated out · " +
    queued +
    " queued";
}
export function parseCsv(text) {
  const rows = [];
  let row = [],
    s = "",
    quoted = false;
  for (let i = 0; i <= text.length; i++) {
    const ch = text[i] ?? "\n";
    if (ch === '"') {
      if (quoted && text[i + 1] === '"') {
        s += '"';
        i++;
      } else quoted = !quoted;
    } else if (!quoted && (ch === "," || ch === "\n")) {
      row.push(s.trim());
      s = "";
      if (ch === "\n") {
        if (row.some(Boolean)) rows.push(row);
        row = [];
      }
    } else s += ch;
  }
  if (quoted) throw Error("Unterminated CSV string");
  const keys = rows.shift();
  return rows.map((r) =>
    Object.fromEntries(
      keys.map((k, i) => [
        k,
        r[i] &&
        Number.isFinite(+r[i]) &&
        k !== "timestamp" &&
        !/^t[1-4]_ns$|^(rise|fall)_ns$/.test(k)
          ? +r[i]
          : r[i],
      ]),
    ),
  );
}
function replay(txt, name) {
  const data = /\.csv$/i.test(name)
    ? parseCsv(txt)
    : /\.jsonl$/i.test(name)
      ? txt
          .trim()
          .split("\n")
          .map((s) => JSON.parse(s))
      : JSON.parse(txt);
  let list = Array.isArray(data) ? data : [data];
  if (!list[0]?.rows) {
    const groups = new Map();
    list.forEach((r) => {
      let k =
        r.session || r.block || r.event
          ? [r.session, r.block || r.source, r.name].join("/")
          : name;
      if (!groups.has(k))
        groups.set(k, { name: r.name || r.source || name, rows: [] });
      groups.get(k).rows.push(r);
    });
    list = [...groups.values()];
  }
  if (!list.length || list.length > 256)
    throw Error("Choose a recording with 1 to 256 traces");
  const traces = list.map((d, i) => {
    if (!Array.isArray(d.rows) || !d.rows.length || d.rows.length > 50000)
      throw Error("Use 1 to 50,000 rows per recording");
    const rows = d.rows.map((r, j) => {
      const t =
        r.t ??
        r.epochMs ??
        (Number.isFinite(r.time) ? r.time * 1000 : j * 1000);
      if (!Number.isFinite(t) || Math.abs(t) > 8e15)
        throw Error("Invalid time in recording");
      return { ...r, seq: j + 1, t, offset: r.offset ?? r.value };
    });
    return {
      name: String(d.name || (d.args?.target || name) + " / " + (i + 1)).slice(
        0,
        72,
      ),
      rows: rows
        .sort((a, b) => a.t - b.t)
        .map((r, j) => ({ ...r, seq: j + 1 })),
      keys: d.keys,
    };
  });
  let first;
  for (const t of traces) {
    const id = crypto.randomUUID();
    first ??= id;
    const f = register(id, t.name, "Replay", t.rows);
    if (t.keys && typeof t.keys === "object")
      f.keys = Object.fromEntries(
        Object.entries(t.keys).map(([k, v]) => [k, String(v).slice(0, 72)]),
      );
  }
  nav("charts", first);
}
function logbook() {
  $("#logs").innerHTML =
    `<h1>Logbook</h1><p>Logger blocks, alarm transitions, markers and host events. Export every matching row or record all new events directly to a file. Use Analyzer to save full signal traces.</p>
 <div class="card"><div class="row"><input id="query" placeholder="Filter text"><select id="category"></select>
 <button id="marker">Add marker</button><button id="disk">Record to disk</button><span class="grow"></span><button id="logcsv">CSV</button><button id="logjson">JSONL</button><button id="clear" class="danger">Clear</button></div>
 <p id="total"></p><div id="report"></div></div>`;
  on("#query", refreshLog, "input");
  on("#category", refreshLog, "change");
  on("#marker", () => {
    const message = prompt("Marker");
    if (message) {
      log({ event: "Marker", source: "Operator", message });
      refreshLog();
    }
  });
  on("#disk", async () => {
    if (writer) return closeFile();
    if (!window.showSaveFilePicker)
      throw Error(
        "Use Chrome or Edge for continuous recording. CSV and JSONL exports work in this browser.",
      );
    const handle = await window.showSaveFilePicker({
      suggestedName: "studio-" + Date.now() + ".jsonl",
    });
    writer = await handle.createWritable();
    $("#disk").textContent = "Finish recording";
  });
  window.addEventListener("beforeunload", (e) => {
    if (writer || queued) {
      e.preventDefault();
      e.returnValue = true;
    }
  });
  on("#logcsv", () => save("events.csv", csv(filtered()), "text/csv"));
  on("#logjson", () =>
    save(
      "events.jsonl",
      filtered()
        .map((r) => JSON.stringify(r))
        .join("\n") + "\n",
      "application/x-ndjson",
    ),
  );
  on("#clear", async () => {
    if (
      await review(
        "Clear the logbook?",
        logs.length + " events will be removed from memory.",
      )
    ) {
      logs.length = dropped = 0;
      refreshLog();
    }
  });
}
const units = {
  offset: "ns",
  innovation: "ns",
  truth: "ns",
  sigma: "ns",
  freq: "ppb",
  estimate: "ns",
  delay: "ns",
  bracket: "ns",
  phase: "ns",
  interval: "ns",
  drift: "ppb/s",
};
let frozen;
function pick(id, key, plot = "Trace") {
  frozen = null;
  $("#freeze").textContent = "Freeze";
  const f = feeds.get(id) || feeds.values().next().value;
  if (!f) return;
  const s = $("#traceSource");
  s.innerHTML = options(
    Object.fromEntries(
      [...feeds].map(([k, d]) => [k, d.kind + " · " + d.name]),
    ),
    f.id,
  );
  const ks = new Set([
    ...Object.keys(f.keys || {}),
    ...f.rows
      .slice(-300)
      .flatMap((r) =>
        Object.keys(r).filter(
          (k) => k !== "t" && k !== "seq" && Number.isFinite(r[k]),
        ),
      ),
  ]);
  if (!ks.size) ks.add("offset");
  $("#metric").innerHTML = options(
    Object.fromEntries([...ks].map((k) => [k, f.keys?.[k] || pretty(k)])),
    key || "offset",
  );
  $("#view").value = plot;
  $("#compare").innerHTML = [...feeds.values()]
    .filter((d) => d !== f && d.kind === f.kind && f.kind !== "Design")
    .map(
      (d) =>
        `<label><input type="checkbox" value="${esc(d.id)}">${esc(d.name)}</label>`,
    )
    .join("");
  if (f.kind === "Design")
    $("#compare").innerHTML = Object.keys(f.keys || {})
      .map(
        (k) =>
          `<label><input type="checkbox" value="${esc(k)}">${esc(f.keys[k])}</label>`,
      )
      .join("");
  $("#big").replaceChildren();
  analysis();
}
function seriesList() {
  const f = feeds.get($("#traceSource").value);
  if (!f) return [];
  const key = $("#metric").value,
    overlay = all("#compare input:checked")
      .map((c) => c.value)
      .slice(0, 7);
  const n = +$("#tail").value;
  return [...new Set([f.kind === "Design" ? key : f.id, ...overlay])]
    .map((k) => {
      const d = f.kind === "Design" ? f : feeds.get(k),
        v = f.kind === "Design" ? k : key;
      return (
        d && { name: d.keys?.[v] || d.name, data: points(d.rows.slice(-n), v) }
      );
    })
    .filter(Boolean);
}
function analysis() {
  if ($("#charts").hidden) return;
  const lines = frozen || seriesList(),
    k = $("#metric").value,
    kind = $("#view").value;
  draw("#big", lines, kind, units[k]);
  $("#stats").innerHTML = table(
    lines
      .filter((s) => s.data.length)
      .map((s) => ({ Trace: s.name, ...stats(s.data.map((r) => r[1])) })),
  );
  $("#legend").innerHTML = lines
    .map((s, i) => `<b style="color:${palette[i]}">${esc(s.name)}</b>`)
    .join(" · ");
}
function charts() {
  $("#charts").innerHTML =
    `<div class="row"><h1>Analyzer</h1><span class="grow"></span><button id="import">Import recording</button><button id="routeMeasure">Measure phase</button><button id="route">Route to design</button><button id="session">Save all traces</button></div>
 <div class="card"><div class="row"><select id="traceSource"></select><select id="metric"></select><select id="view">${options(plots)}</select><select id="tail">${options({ 0: "All samples", 100: "Last 100", 1000: "Last 1k", 5000: "Last 5k" })}</select>
 <button id="freeze">Freeze</button><button id="png">PNG</button><button id="raw">Source CSV</button></div>
 <details><summary>Overlay signals · up to 7</summary><div id="compare" class="row tabs"></div></details>
 <div class="row" id="legend"></div><div class="chart" id="big"></div>
 <p class="note">Scroll to zoom, drag to pan, double click to reset. Statistics use the selected sample window. Stability assumes phase in ns. Spectrum uses a Hann window on the latest power of two. Orange shading indicates holdover.</p><div id="stats"></div></div>`;
  on("#import", () => file(".csv,.json,.jsonl", replay));
  on("#traceSource", () => pick($("#traceSource").value), "change");
  on(
    "#charts",
    (e) => {
      if (e.target.id !== "traceSource") {
        frozen = null;
        $("#freeze").textContent = "Freeze";
        $("#big").replaceChildren();
        analysis();
      }
    },
    "change",
  );
  on("#freeze", () => {
    frozen = frozen ? null : seriesList();
    $("#freeze").textContent = frozen ? "Resume" : "Freeze";
    analysis();
  });
  on("#session", () =>
    json(
      "timing-session",
      [...feeds.values()].filter((d) => d.rows.length),
    ),
  );
  on("#raw", () =>
    save("trace.csv", csv(feeds.get($("#traceSource").value).rows), "text/csv"),
  );
  on("#png", () =>
    $("#big canvas").toBlob((b) => save("plot.png", b, "image/png")),
  );
  on("#routeMeasure", () => {
    const d = feeds.get($("#traceSource").value),
      key = $("#metric").value;
    if (!d) throw Error("Choose a phase source.");
    if (key === "offset" || key === "phase") return nav("measure", d.id);
    return awaitPhase(d, key);
  });
  async function awaitPhase(d, key) {
    const rows = d.rows
      .filter((r) => Number.isFinite(r[key]))
      .map((r) => ({ t: r.t, offset: r[key] }));
    if (rows.length < 2) {
      note("Choose a numeric phase trace.");
      return;
    }
    if (
      await review(
        "Use as phase in ns?",
        d.name + " / " + (d.keys?.[key] || key),
        "Copies the selected numeric trace into Measurements as nanoseconds.",
      )
    ) {
      const id = crypto.randomUUID();
      register(id, d.name + " / " + (d.keys?.[key] || key), "Snapshot", rows);
      nav("measure", id);
    }
  }
  on("#route", () => {
    let id = $("#traceSource").value;
    if (id === "graph") return nav("design");
    nav("design", id, $("#metric").value);
  });
}
const tuning = {
  kp: ["Kp", 0.35],
  ki: ["Ki", 0.025],
  noise: ["Noise (ns)", 50],
  process: ["Process noise", 2],
  window: 24,
  limit: ["Limit (ppb)", 50000],
  lock: ["Lock (ns)", 250],
};
let trials = {};
function bench(research) {
  const modes = [
    "PI",
    "Adaptive PI",
    "LinReg",
    "Kalman",
    ...(research ? ["Adaptive Kalman", "IMM"] : []),
    "Null frequency",
    "Monitor",
  ];
  $("#bench").innerHTML =
    `<h1>Servo lab</h1><p>Closed-loop simulation with the same oscillator disturbances for each controller. A phase step occurs one third of the way through the run.</p>
 <div class="split"><form id="trial" class="card"><h2>Experiment</h2><div class="row tabs">${modes.map((m, i) => `<label><input type="checkbox" value="${m}" ${i < 6 && m !== "Null frequency" && m !== "Monitor" ? "checked" : ""}>${m}</label>`).join("")}</div>
 <div class="fields">${fields({ hz: ["Rate (Hz)", 2], count: ["Samples", 600], initial: ["Initial phase (ns)", 5000], skew: ["Skew (ppb)", 400], jump: ["Step (ns)", 3000], drift: ["Drift (ppb/s)", 0.05], wander: ["Wander", 0.3], seed: 42, holdAt: ["Hold at (%)", 60], holdFor: ["Duration (%)", 18] })}</div>
 <details><summary>Tuning and noise</summary><div class="fields">${fields(tuning)}</div></details><button class="primary full">Run comparison</button></form>
 <div class="card"><div class="row"><select id="variable">${options(["truth", "offset", "freq", "estimate", "innovation", "drift", "sigma"])}</select><select id="projection">${options(plots)}</select><select id="which"></select><button id="inspectRun">Analyze</button><button id="trials">Save</button></div>
 <div id="keys" class="row"></div><div id="labPlot" class="chart"></div><p class="note">Orange marks holdover. Truth is the simulated phase error before measurement noise. Compare the entire record below.</p><div id="ranking" style="overflow:auto"></div></div></div>`;
  on(
    "#trial",
    async (e) => {
      e.preventDefault();
      const config = {
        ...read("#trial"),
        modes: all("#trial input:checked").map((c) => c.value),
      };
      trials = await api("simulate", config);
      for (const [k, rows] of Object.entries(trials))
        register("lab:" + k, k, "Lab", rows).config = config;
      $("#which").innerHTML = options(Object.keys(trials));
      renderBench();
    },
    "submit",
  );
  on("#variable", renderBench, "change");
  on("#projection", renderBench, "change");
  on("#inspectRun", () =>
    nav(
      "charts",
      "lab:" + $("#which").value,
      $("#variable").value,
      $("#projection").value,
    ),
  );
  on("#trials", () =>
    json(
      "servo-experiment",
      Object.keys(trials).map((k) => feeds.get("lab:" + k)),
    ),
  );
}
function renderBench() {
  const k = $("#variable").value,
    series = Object.entries(trials).map(([name, rows]) => ({
      name,
      data: points(rows, k),
    }));
  $("#keys").innerHTML = series
    .map(
      (s, i) =>
        `<span class="trace" style="--color:${palette[i]}">${s.name}</span>`,
    )
    .join("");
  $("#labPlot").replaceChildren();
  draw("#labPlot", series, $("#projection").value, units[k]);
  $("#ranking").innerHTML = table(
    series
      .filter((s) => s.data.length)
      .map((s) => {
        const a = stats(s.data.map((p) => p[1]));
        return {
          Servo: s.name,
          RMS: a.RMS,
          Sigma: a.Sigma,
          "P95 |x|": a["P95 |x|"],
          "P99 |x|": a["P99 |x|"],
          Peak: Math.max(-a.Min, a.Max),
        };
      })
      .sort((a, b) => a.RMS - b.RMS),
  );
}
export function records(features) {
  logbook();
  charts();
  bench(features.research);
  if (features.research) research();
  window.addEventListener("navigate", ({ detail: d }) => {
    if (d.page === "charts") pick(d.id, d.key, d.plot);
    if (d.page === "bench") {
      if (!Object.keys(trials).length) $("#trial").requestSubmit();
      else renderBench();
    }
    if (d.page === "logs") refreshLog();
  });
  setInterval(() => {
    if (!$("#logs").hidden) refreshLog();
    if (!frozen) analysis();
  }, 650);
  window.addEventListener("resize", () => {
    if (!$("#bench").hidden) renderBench();
    analysis();
  });
}

function research() {
  $("#charts").insertAdjacentHTML(
    "beforeend",
    `<div class="card"><h2>PTPBox research tools</h2><p>Run offline analysis on the selected phase data in ns. Uses up to 512 recent samples. Multi-channel tools use overlays with matching timestamps, in display order. ARX uses the first trace as input and the second as response. PI optimization only recommends gains.</p>
 <div class="row"><select id="method">${options(["Stability", "Change points", "Fractal analysis", "Entropy", "PI optimization", "Ensemble clock", "Dynamic modes", "Spectral cascade", "ARX response", "Stability atlas"])}</select><div id="gains" class="row tabs" hidden>${fields({ kp: ["Kp", 0.35], ki: ["Ki", 0.025] })}</div><button class="primary" id="study">Run study</button><button id="saveStudy" disabled>Save report</button></div>
 <div class="row" id="findings"></div><pre hidden id="results"></pre></div>`,
  );
  let result;
  on(
    "#method",
    () => ($("#gains").hidden = $("#method").value !== "PI optimization"),
    "change",
  );
  on("#study", async () => {
    $("#study").disabled = true;
    $("#saveStudy").disabled = true;
    $("#results").hidden = true;
    $("#findings").textContent = "Computing…";
    try {
      const method = $("#method").value;
      const multi = [
        "Ensemble clock",
        "Dynamic modes",
        "Spectral cascade",
        "ARX response",
        "Stability atlas",
      ].includes(method);
      let traces = (frozen || seriesList()).slice(0, multi ? 8 : 1);
      if (!traces.length || traces.some((t) => t.data.length < 32))
        throw Error("Select 32 or more samples per trace");
      const end = Math.min(...traces.map((t) => t.data.at(-1)[0]));
      const ref = traces[0].data.filter((p) => p[0] <= end).slice(-512);
      if (ref.length < 32) throw Error("No shared capture interval");
      const period = (ref.at(-1)[0] - ref[0][0]) / (ref.length - 1);
      if (
        period <= 0 ||
        ref.some(
          ([t], i) => i && Math.abs((t - ref[i - 1][0]) / period - 1) > 0.1,
        )
      )
        throw Error("Requires regular sample spacing within 10%");
      const channels = traces.map((s) => {
        let i = 0;
        return ref.map(([t]) => {
          while (
            i + 1 < s.data.length &&
            Math.abs(s.data[i + 1][0] - t) < Math.abs(s.data[i][0] - t)
          )
            i++;
          if (Math.abs(s.data[i][0] - t) > 0.25 * period)
            throw Error(
              "Overlay timestamps must match to within one quarter sample",
            );
          return s.data[i][1];
        });
      });
      const params = { method, period, channels, ...read("#gains") };
      const data = await api("research", params);
      result = {
        ...params,
        names: traces.map((t) => t.name),
        start: ref[0][0],
        data,
      };
      $("#saveStudy").disabled = false;
      $("#findings").innerHTML = Object.entries(
        data.summary || data.recommendation || data,
      )
        .filter(
          ([, v]) =>
            typeof v === "number" || (typeof v === "string" && v.length < 30),
        )
        .slice(0, 5)
        .map(
          ([k, v]) =>
            `<div class="metric"><small>${esc(k.replaceAll("_", " "))}</small><b>${esc(typeof v === "number" ? fmt(v) : v)}</b></div>`,
        )
        .join("");
      $("#results").hidden = false;
      $("#results").textContent =
        method +
        " · " +
        result.names.join(" / ") +
        " · " +
        ref.length +
        " samples\n" +
        JSON.stringify(data, null, 2);
    } catch (e) {
      $("#findings").textContent = e.message;
    } finally {
      $("#study").disabled = false;
    }
  });
  on("#saveStudy", () => json("PTPBox-study", result));
}
export const diskActive = () => !!writer || queued > 0;
