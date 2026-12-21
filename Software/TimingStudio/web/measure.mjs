import {
  $,
  api,
  feeds,
  register,
  changed,
  push,
  on,
  options,
  csv,
  save,
  json,
  esc,
  fmt,
  nav,
  note,
  palette,
} from "./ui.mjs";
import { log, parseCsv } from "./records.mjs";
import { draw, table } from "./plots.mjs";
import {
  analyze,
  unit,
  names,
  tauKeys,
  masks,
  assess,
  exchange,
} from "./metrology.mjs";
import { decodeCapture, ingest } from "./captures.mjs";
import { reportPdf } from "./report.mjs";

const demo = {
  id: "example",
  kind: "Example",
  name: "Packet clock",
  rows: Array.from({ length: 2400 }, (_, i) => {
    const t = i * 125,
      phase = 4 * Math.sin(i / 60) + i / 120 + (i >= 1280 ? 34 : 0);
    const f = 5200 + phase + 16 * Math.sin(0.79 * i) ** 2 + (i % 81 ? 0 : 65);
    const r = 5200 - phase + 12 * Math.sin(0.29 * i) ** 2 + (i % 111 ? 0 : 43);
    return { t, offset: (f - r) / 2, f, r, delay: (f + r) / 2 };
  }),
};
const source = (id) => (id === demo.id ? demo : feeds.get(id));
const value = (id) => $("#m-" + id).value;
const setting = (id) =>
  id === "tail" ? Number(value(id)) : $("#m-" + id).valueAsNumber;
const available = (d) =>
  d.kind !== "Design" &&
  d.rows
    .slice(-50000)
    .some((r) =>
      [
        "offset",
        "phase",
        "ql",
        "rate",
        "pulse",
        "f",
        "delay",
        "iat",
        "bracket",
      ].some((k) => Number.isFinite(r[k])),
    );
const label = (d) => d.kind + " / " + d.name;
const markup = `<div class="row m-head"><h1>Measurements</h1><span id="m-state"></span><span class="grow"></span>
<button id="m-import">Import capture</button><input type="file" id="m-file" accept=".pcap,.cap,.csv,.json" hidden>
<button id="m-freeze">Freeze</button><button id="m-csv">CSV</button><button id="m-json">Snapshot</button><button class="primary" id="m-pdf">PDF report</button></div>
<div class="m-controls">
<label>Measurement channel<select id="m-source"></select></label>
<label>Subtract reference<select id="m-ref"></select></label>
<label>Metric<select id="m-metric"></select></label>
<label>View<select id="m-view"><option>Trace</option><option>Histogram</option><option>CDF</option></select></label>
<label>Window<select id="m-tail"><option value="0">All retained</option><option value="60">Last minute</option><option value="600">Last 10 min</option><option value="3600">Last hour</option></select></label>
</div>
<div id="m-type" class="note"></div>
<div id="m-tiles"></div>
<div class="card m-card">
<div class="row"><h2 id="m-title"></h2><span class="grow"></span><span id="m-result"></span><button id="m-reset">Fit</button><button id="m-send">Send to Analyzer</button></div>
<div class="chart" id="m-plot"></div>
<div class="row" id="m-legend"></div><div class="note" id="m-warning"></div></div>
<div class="m-panels">
<details open><summary>Limits &amp; masks</summary>
<div class="row"><label><span id="m-unit"></span><input id="m-limit" type="number" min="0" step="any" placeholder="Off"></label>
<button id="m-demo">Example limits</button><button id="m-clear">Clear</button></div>
<p>Limits apply to the primary channel. Enter up to six curves, one point per line, as name, metric, tau in seconds, limit. Use mtie, tdev, matie or mafe.</p>
<textarea id="m-mask" rows="4" placeholder="Lab,mtie,1,100&#10;Lab,mtie,100,400"></textarea>
<div class="row"><button id="m-apply">Apply masks</button><button id="m-maskSave">Save limits</button><button id="m-maskOpen">Load limits</button></div>
<div id="m-checks"></div><small>Engineering checks at sampled intervals. No compliance certification.</small></details>
<details open><summary>Channels &amp; filters</summary><div id="m-overlay"></div>
<div class="row"><label>Subtract bias · ns<input id="m-bias" type="number" value="0" step="any"></label><label>Low-pass corner · Hz<input id="m-cutoff" type="number" value="0.1" min="0" step="any"></label></div>
<p>TE uses corrected phase. TIE is change from the first point. Dynamic TE removes the window mean. Constant TE requires 1000 s at 1 Hz or faster. The high-pass trace subtracts a first-order low-pass estimate. Relative TE interpolates the reference within common time coverage.</p></details>
<details open><summary>Packet selection</summary>
<label>Selection rule<select id="m-select"><option value="fast">Fastest percentile</option><option value="band">Floor band</option><option value="cluster">Densest cluster</option></select></label>
<div class="row"><label>Window · s<input type="number" id="m-window" value="10" min="0" step="any"></label><label>Fastest · %<input type="number" id="m-percent" value="1" min="0" max="100" step="any"></label><label>Band · ns<input type="number" id="m-band" value="150000" min="0" step="any"></label></div>
<button id="m-apts">200 s / 0.25% example</button>
<p>Selection uses independent forward and reverse delays in complete, disjoint windows. Floor percentages use received packets within the band above each direction’s observed minimum.</p></details>
<details><summary>Live NTP from Linux</summary><p>One server at a time. Use a server you operate or have permission to query. UDP 123, software timestamps, no clock adjustment. Repeats every 16 s while this tool is open.</p>
<div class="row"><input aria-label="NTP server IP" id="m-ip" placeholder="Server IP"><button id="m-ntp">Start NTP</button></div><p id="m-ntpstatus"></p></details>
<details><summary>Inputs &amp; timestamp conventions</summary>
<p>Open a Studio recording, classic Ethernet PCAP, JSON or CSV. Use t in ms or time_s in seconds. Phase, recovered SyncE, 1PPS or externally measured radio timing use te_ns or tie_ns. ESMC uses ql (0 to 15). Pulse pairs use rise_ns and fall_ns.</p>
<p>Exchange columns t1_ns,t2_ns,t3_ns,t4_ns are integer nanoseconds (strings for large JSON values). Use optional directional corrections cf_ns and cr_ns. Offset is responder minus initiator. PTP uses Sync transmit/receive then Delay_Req transmit/receive. NTP uses request transmit/receive then reply transmit/receive. Path asymmetry biases the result.</p>
<p>Capture NTP at the client. PTP Sync captures show arrival variation with clock drift, never inferred slave time. Radio, frequency and phase readings require appropriate external hardware.</p><button id="m-template">Save exchange example</button></details>
<details><summary>Report details</summary><label>Test name<input id="m-test" maxlength="90" placeholder="Clock characterization"></label><label>Reference and test conditions<textarea rows="3" id="m-notes" maxlength="360"></textarea></label></details></div>
<div class="card"><h2>Measurement results</h2><div id="m-stats"></div><div id="m-wander"></div></div>
<div class="card"><h2>Recent limit violations</h2><div id="m-events"></div></div>`;

export function measurements() {
  const page = $("#measure");
  page.innerHTML = markup;
  const active = () => !page.hidden;
  let paused = null,
    state = null,
    overlay = new Set(),
    curves = [],
    alarm = "",
    timer = null,
    tick = 0,
    reading = null,
    limits = {},
    cached = "",
    manual = false;
  const list = () => [
    ...[...feeds.values()].filter((d) => d.rows.length && available(d)),
    demo,
  ];
  function inputs() {
    const a = paused ? [...paused.values()] : list(),
      optionsFor = (d) => [d.id, label(d)],
      id = value("source"),
      ref = value("ref");
    const signature = JSON.stringify(a.map(optionsFor));
    if (signature === cached) return;
    cached = signature;
    const current =
      a.some((d) => d.id === id) && (manual || id !== demo.id) ? id : a[0].id;
    $("#m-source").innerHTML = options(
      Object.fromEntries(a.map(optionsFor)),
      current,
    );
    $("#m-ref").innerHTML = options(
      {
        "": "Channel phase",
        ...Object.fromEntries(
          a
            .filter(
              (d) =>
                d.id !== current &&
                d.rows.some((v) => Number.isFinite(v.offset)),
            )
            .map(optionsFor),
        ),
      },
      ref,
    );
    $("#m-overlay").innerHTML =
      a
        .filter((d) => d.id !== current && d.id !== value("ref"))
        .map(
          (d) =>
            `<label><input type="checkbox" value="${esc(d.id)}" ${overlay.has(d.id) ? "checked" : ""}>${esc(label(d))}</label>`,
        )
        .join("") ||
      "<small>Import more channels to overlay up to six.</small>";
  }
  function reset() {
    state = null;
    alarm = "";
    $("#m-plot").replaceChildren();
  }
  const curveData = () => ({ limits, curves });
  function config() {
    return {
      ...Object.fromEntries(
        ["bias", "cutoff", "tail", "window", "percent", "band"].map((k) => [
          k,
          setting(k),
        ]),
      ),
      selection: value("select"),
    };
  }
  const get = (id) => paused?.get(id) || source(id);
  function snapshot() {
    if (!state) throw Error("No measurement available.");
    return {
      ...state,
      test: value("test") || "Clock characterization",
      notes: value("notes"),
      ...curveData(),
    };
  }
  function render() {
    if (!active()) return;
    try {
      inputs();
      const main = get(value("source")),
        ref = get(value("ref")),
        settings = config();
      if (value("ref") && !ref)
        throw Error("The reference is unavailable. Select another source.");
      const rows = (d) =>
        d.rows
          .filter(
            (v) =>
              !(v.message || v.state) ||
              Number.isFinite(v.offset) ||
              Number.isFinite(v.phase) ||
              Number.isFinite(v.delay),
          )
          .map((v) =>
            v.offset == null && Number.isFinite(v.phase)
              ? { ...v, offset: v.phase }
              : v,
          );
      const result = analyze(rows(main), settings, ref ? rows(ref) : null),
        { stats, series, warnings } = result;
      const keys = Object.keys(names).filter((k) => series[k]?.length);
      const selected = value("metric") || "te";
      if ($("#m-metric").dataset.keys !== keys.join()) {
        $("#m-metric").innerHTML = options(
          Object.fromEntries(keys.map((k) => [k, names[k]])),
          selected,
        );
        $("#m-metric").dataset.keys = keys.join();
        if (!keys.includes(selected)) reset();
      }
      const k = value("metric"),
        u = unit(k),
        data = series[k],
        tau = tauKeys.includes(k),
        view = value("view");
      if (!data) throw Error("Insufficient data for this metric.");
      if ($("#m-limit").dataset.key !== k) {
        $("#m-limit").value = limits[k] ?? "";
        $("#m-limit").dataset.key = k;
      }
      $("#m-unit").textContent =
        (["fpp", "rpp"].includes(k) ? "Minimum" : "Absolute limit") + " · " + u;
      const lines = [{ name: main.name, data }],
        checks = [];
      const addTest = (curve, raw) => {
        const assessment = assess(raw, curve);
        if (
          assessment.status === "PASS" &&
          ((["chosen", "chosenF", "chosenR", "rpp", "fpp"].includes(
            curve.key,
          ) &&
            assessment.tested < stats["Full windows"]) ||
            (result.irregular &&
              !["ql", "iat", "missing", "rate", "duty", "pulse"].includes(
                curve.key,
              )))
        ) {
          assessment.status = "INCOMPLETE";
        }
        checks.push({ name: curve.name, key: curve.key, ...assessment });
        if (k === curve.key && view === "Trace")
          lines.push({
            name: curve.name,
            data: curve.points,
            color: palette[(checks.length + 2) % 8],
          });
      };
      for (const [key, limit] of Object.entries(limits)) {
        const raw = series[key] || [],
          points = raw.length
            ? [
                [raw[0][0], limit],
                [raw.at(-1)[0], limit],
              ]
            : [];
        if (raw.length === 1) points.pop();
        const minimum = ["fpp", "rpp"].includes(key);
        addTest(
          {
            name: minimum ? "Min " + names[key] : "|" + names[key] + "|",
            key,
            points,
            minimum,
          },
          raw,
        );
        if (k === key && view === "Trace" && data.some((p) => p[1] < 0))
          lines.push({
            name: "Lower bound",
            data: points.map(([x, y]) => [x, -y]),
            color: palette[3],
          });
      }
      for (const curve of curves) addTest(curve, series[curve.key]);
      for (const id of overlay) {
        if (id === main.id || id === ref?.id) continue;
        const d = get(id);
        if (!d) continue;
        try {
          const other = analyze(rows(d), settings, ref ? rows(ref) : null)
            .series[k];
          if (other) lines.push({ name: d.name, data: other });
          else warnings.push("No matching metric for " + d.name);
        } catch (e) {
          warnings.push(d.name + " · " + e.message);
        }
      }
      const status = checks.some((c) => c.status === "FAIL")
        ? "FAIL"
        : checks.some((c) => c.status === "INCOMPLETE")
          ? "INCOMPLETE"
          : checks.length
            ? "PASS"
            : "NO LIMITS";
      const origin =
        main.id === demo.id ||
        ref?.id === demo.id ||
        [main.kind, ref?.kind].some(
          (v) =>
            v === "Lab" || v === "Imported Lab" || v === "Imported Example",
        )
          ? "SIMULATION"
          : paused
            ? "FROZEN"
            : main.active
              ? "LIVE"
              : "RECORDING";
      if (origin === "SIMULATION" && checks.length)
        warnings.push(
          "A simulated source contributes to the primary measurement.",
        );
      if (ref)
        warnings.push("Relative phase uses common timestamp coverage only.");
      if (main.kind === "Linux")
        warnings.push(
          "NTP software timestamps. The responder is the measured clock.",
        );
      if (overlay.has(demo.id))
        warnings.push("Overlay includes simulated packet data.");
      if (series.ql)
        warnings.push(
          "ESMC codes are raw SSM nibbles. Meaning depends on the network option.",
        );
      $("#m-state").textContent = origin;
      $("#m-title").textContent =
        names[k] + " · " + u + (tau ? " vs τ (s)" : "");
      $("#m-result").textContent = status;
      $("#m-result").className = "m-" + status;
      $("#m-type").textContent =
        label(main) +
        (ref ? " minus " + ref.name : "") +
        " · " +
        fmt(stats["Span · s"]) +
        " s · " +
        stats.Samples +
        " samples" +
        (main.kind.endsWith("PCAP")
          ? " · Monitor clock and capture point affect the result."
          : "");
      const summary = [
        "Mean TE · ns",
        "Max |TE| · ns",
        "TE pk-pk · ns",
        "Slope · ppb",
      ].filter((key) => key in stats);
      $("#m-tiles").innerHTML = [
        ["Latest · " + u, data.at(-1)[1]],
        ...summary.map((key) => [key, stats[key]]),
        ["Cadence · Hz", stats["Cadence · Hz"]],
      ]
        .map(
          ([key, num]) =>
            `<div><small>${esc(key)}</small><strong>${fmt(num)}</strong></div>`,
        )
        .join("");
      draw("#m-plot", lines, view, u);
      $("#m-legend").innerHTML = lines
        .map(
          (s, i) =>
            `<span style="color:${s.color || palette[i % 8]}">● ${esc(s.name)}</span>`,
        )
        .join("");
      if (series.fpp && stats["Paired windows"] < stats["Full windows"])
        warnings.push("Some windows have no selected pair.");
      if (series.reverse && !series.chosen)
        warnings.push(
          "No complete paired packet windows. Check duration and selection.",
        );
      $("#m-warning").textContent = warnings.join(" ");
      $("#m-checks").innerHTML = table(
        checks.map((c) => ({
          Test: c.name,
          Result: c.status,
          N: c.tested,
          Margin: c.margin ?? "n/a",
          Unit: unit(c.key),
        })),
      );
      const incidents = checks.flatMap((c) =>
        c.violations.slice(-20).map((v) => ({
          Test: c.name,
          Axis: tauKeys.includes(c.key) ? "τ (s)" : "Time (s)",
          At: v.x.toFixed(4),
          Value: v.y,
          Limit: v.limit,
          Unit: unit(c.key),
        })),
      );
      $("#m-events").innerHTML =
        table(incidents) ||
        "<small>No violations in the current window.</small>";
      $("#m-stats").innerHTML = table(
        Object.entries(stats).map(([Metric, Value]) => ({ Metric, Value })),
      );
      $("#m-wander").innerHTML = table(
        (series.mtie || []).map(([t, v], i) => ({
          "τ · s": t,
          "MTIE ns": v,
          "TDEV ns": series.tdev?.[i]?.[1] ?? "",
          "MATIE ns": series.matie?.[i]?.[1] ?? "",
          "MAFE ppb": series.mafe?.[i]?.[1] ?? "",
        })),
      );
      const next = main.id + checks.map((c) => c.name + c.status).join("/");
      if (next !== alarm && checks.length)
        log({
          event: "Measurement limits",
          name: label(main),
          message: checks.map((c) => c.name + " " + c.status).join(", "),
        });
      alarm = next;
      state = {
        created: new Date().toISOString(),
        channel: label(main),
        origin,
        reference: ref?.name || "Channel phase",
        settings,
        status,
        metric: names[k],
        unit: u,
        view,
        stats,
        checks,
        warnings,
        series,
        lines,
        first: result.first,
        last: result.last,
      };
    } catch (e) {
      state = null;
      $("#m-warning").textContent = e.message;
      for (const id of [
        "plot",
        "legend",
        "tiles",
        "result",
        "stats",
        "events",
        "checks",
        "wander",
        "title",
        "type",
        "state",
      ])
        $("#m-" + id).replaceChildren();
    }
  }
  function switchInput(id) {
    manual = true;
    paused = null;
    $("#m-freeze").textContent = "Freeze";
    overlay.clear();
    cached = "";
    if (id) {
      inputs();
      $("#m-source").value = id;
      $("#m-ref").value = "";
      cached = "";
    }
    reset();
    render();
  }
  on("#m-source", () => switchInput(value("source")), "change");
  on(
    "#m-ref",
    () => {
      cached = "";
      overlay.clear();
      reset();
      render();
    },
    "change",
  );
  on(
    "#m-overlay",
    (e) => {
      const i = e.target;
      if (i.checked && overlay.size >= 5) {
        i.checked = false;
        throw Error("Select up to five additional channels.");
      }
      if (i.checked) overlay.add(i.value);
      else overlay.delete(i.value);
      reset();
      render();
    },
    "change",
  );
  for (const id of [
    "metric",
    "view",
    "tail",
    "bias",
    "cutoff",
    "select",
    "window",
    "percent",
    "band",
  ])
    on(
      "#m-" + id,
      () => {
        reset();
        render();
      },
      "change",
    );
  on("#m-reset", () => {
    reset();
    render();
  });
  on("#m-freeze", () => {
    if (paused) paused = null;
    else
      paused = new Map(
        list().map((d) => [d.id, { ...d, rows: d.rows.slice() }]),
      );
    cached = "";
    $("#m-freeze").textContent = paused ? "Resume" : "Freeze";
    render();
  });
  on(
    "#m-limit",
    () => {
      if (!value("metric")) throw Error("Select a metric first.");
      if (!value("limit")) delete limits[value("metric")];
      else if (setting("limit") >= 0)
        limits[value("metric")] = setting("limit");
      else {
        $("#m-limit").value = limits[value("metric")] ?? "";
        throw Error("Absolute limits must be positive or zero.");
      }
      render();
    },
    "change",
  );
  on("#m-apply", () => {
    curves = masks(value("mask"));
    render();
  });
  on("#m-clear", () => {
    curves = [];
    limits = {};
    $("#m-mask").value = $("#m-limit").value = "";
    render();
  });
  on("#m-demo", () => {
    $("#m-mask").value =
      "Lab drift,mtie,1,100\nLab drift,mtie,10,200\nLab drift,mtie,100,400\nLab noise,tdev,1,20\nLab noise,tdev,10,50";
    curves = masks(value("mask"));
    if ($("#m-metric option[value=mtie]")) $("#m-metric").value = "mtie";
    $("#m-view").value = "Trace";
    reset();
    render();
  });
  on("#m-apts", () => {
    $("#m-window").value = 200;
    $("#m-percent").value = 0.25;
    $("#m-select").value = "fast";
    render();
  });
  on("#m-maskSave", () =>
    json("measurement-limits", { limits, mask: value("mask") }),
  );
  on("#m-maskOpen", () => {
    const f = $("#m-file");
    f.dataset.action = "limits";
    f.value = "";
    f.click();
  });
  on("#m-import", () => {
    const f = $("#m-file");
    f.dataset.action = "data";
    f.value = "";
    f.click();
  });
  on(
    "#m-file",
    async (e) => {
      const f = e.target.files[0];
      if (!f) return;
      if (f.size > 32000000) throw Error("Use a capture below 32 MB.");
      if (e.target.dataset.action === "limits") {
        const v = JSON.parse(await f.text());
        if (
          typeof v.mask !== "string" ||
          !v.limits ||
          Object.entries(v.limits).some(
            ([k, x]) =>
              !Object.hasOwn(names, k) || !Number.isFinite(x) || x < 0,
          )
        )
          throw Error("Invalid limit file.");
        curves = masks(v.mask);
        limits = v.limits;
        $("#m-limit").dataset.key = "";
        $("#m-mask").value = v.mask;
        render();
        return;
      }
      let groups;
      if (/\.(pcap|cap)$/i.test(f.name)) {
        const capture = decodeCapture(await f.arrayBuffer());
        groups = capture.groups;
        note(
          `${capture.count} frames · ${groups.length} flows · ${capture.skipped} rejected or unpaired`,
        );
      } else {
        const txt = await f.text();
        groups = ingest(
          /\.csv$/i.test(f.name) ? parseCsv(txt) : JSON.parse(txt),
        );
      }
      const added = groups.map((g) =>
        register(
          crypto.randomUUID(),
          String(g.name || f.name),
          "Imported " + g.kind,
          g.rows,
        ),
      );
      switchInput(added[0].id);
    },
    "change",
  );
  on("#m-template", () =>
    save(
      "exchange-example.csv",
      "t1_ns,t2_ns,t3_ns,t4_ns,cf_ns,cr_ns\n0,5100,10000,14900,0,0\n1000000000,1000005120,1000010000,1000014880,0,0\n",
      "text/csv",
    ),
  );
  on("#m-csv", () => {
    const s = snapshot();
    save(
      "measurement.csv",
      csv(
        Object.entries(s.series).flatMap(([key, a]) =>
          a.map(([x, y]) => ({
            metric: names[key],
            axis: tauKeys.includes(key) ? "tau_s" : "time_s",
            x,
            y,
            unit: unit(key),
          })),
        ),
      ),
      "text/csv",
    );
  });
  on("#m-json", () => json("measurement-snapshot", snapshot()));
  on("#m-pdf", () =>
    save(
      "measurement-report.pdf",
      reportPdf(snapshot(), $("#m-plot canvas")),
      "application/pdf",
    ),
  );
  on("#m-send", () => {
    const s = snapshot(),
      id = crypto.randomUUID(),
      k = value("metric");
    const metric =
      unit(k) === "ns" ? "offset" : unit(k) === "ppb" ? "freq" : "value";
    register(
      id,
      s.metric + " · " + s.channel,
      "Measurement",
      s.series[k].map(([x, y], i) => ({
        seq: i + 1,
        t: x * 1000,
        [metric]: y,
      })),
    );
    nav("charts", id, metric);
  });
  function end() {
    tick++;
    clearTimeout(timer);
    if (reading) {
      reading.active = false;
      changed();
    }
    if (reading) $("#m-ntpstatus").textContent += " · stopped";
    reading = null;
    $("#m-ntp").textContent = "Start NTP";
    $("#m-ip").disabled = false;
  }
  on("#m-ntp", async () => {
    if (reading) {
      end();
      return;
    }
    const address = value("ip").trim();
    if (!address) throw Error("Enter an NTP server IP.");
    const gen = ++tick;
    $("#m-ip").disabled = true;
    $("#m-ntp").textContent = "Stop NTP";
    reading = register(
      crypto.randomUUID(),
      "NTP · " + address,
      "Linux",
      [],
      true,
    );
    const sample = async () => {
      if (gen !== tick) return;
      try {
        const v = await api("ntp", { address });
        if (gen !== tick) return;
        const row = {
          ...exchange(v),
          stratum: v.stratum,
          seq: reading.rows.length + 1,
        };
        push(reading, row);
        if (reading.rows.length === 1) switchInput(reading.id);
        $("#m-ntpstatus").textContent =
          `${address} · stratum ${v.stratum} · ${fmt(row.offset)} ns · ${reading.rows.length} exchanges`;
        timer = setTimeout(sample, 16050);
      } catch (e) {
        if (gen === tick) {
          $("#m-ntpstatus").textContent = e.message;
          end();
        }
      }
    };
    await sample();
  });
  window.addEventListener("navigate", (e) => {
    if (e.detail.page === "measure") {
      if (e.detail.id) {
        const d = feeds.get(e.detail.id);
        if (!d || !available(d)) {
          note("This trace has no timing samples yet.");
          nav("charts", e.detail.id);
          return;
        }
        switchInput(d.id);
        return;
      }
      render();
    } else if (reading) end();
  });
  window.addEventListener("resize", render);
  setInterval(() => {
    if (active() && !paused) render();
  }, 1000);
}
