import {
  $,
  on,
  esc,
  note,
  review,
  fields,
  options,
  read,
  fmt,
  json,
  file,
  register,
  feeds,
  nav,
  api,
  push,
} from "./ui.mjs";
import { table, draw, points } from "./plots.mjs";
import { log } from "./records.mjs";
let inv,
  jobs = [],
  queue = [],
  busy = false,
  focus,
  config;
const logging = new Set();
const net = ["Grandmaster", "Follower", "Boundary", "Automatic"];
const tuning = {
  kp: ["Kp", 0.35],
  ki: ["Ki", 0.025],
  window: 24,
  noise: ["Noise (ns)", 100],
  process: ["Process noise", 2],
  lock: ["Lock (ns)", 250],
};
function editor(p = {}) {
  const role = p.role || "Compare",
    native = p.engine === "phc2sys";
  const clocks = inv.clocks.map((c) => c.id),
    times = [...clocks, "CLOCK_REALTIME"],
    nics = inv.interfaces.map((n) => n.id);
  const modes = inv.servos
    .slice(1)
    .filter((m) => inv.research || !["Adaptive Kalman", "IMM"].includes(m));
  let spec = { role: ["Role", role, inv.roles] },
    msg = "",
    ok = true;
  if (net.includes(role)) {
    spec.nic = ["Interface", nics[0], nics];
    if (role === "Boundary") spec.peer = ["Second port", nics[1], nics];
    Object.assign(spec, {
      timestamp: ["Timestamping", "hardware", ["hardware", "software"]],
      domain: 0,
      transport: ["Transport", "UDPv4", ["UDPv4", "UDPv6", "L2"]],
      delay: ["Delay", "E2E", ["E2E", "P2P"]],
      priority1: 128,
      priority2: 128,
      syncLog: ["Sync log₂ s", 0],
      announceLog: ["Announce log₂ s", 1],
      utc: ["TAI minus UTC (s)", 37],
      asymmetry: ["Asymmetry (ns)", 0],
    });
    if (role !== "Grandmaster") {
      spec.servo = [
        "Servo",
        "PI",
        ["PI", "LinReg", "Null frequency", "Monitor"],
      ];
      if (!p.servo || p.servo === "PI")
        Object.assign(spec, { kp: tuning.kp, ki: tuning.ki });
    }
    msg =
      role === "Grandmaster"
        ? "Announces an unqualified class 248 clock. Verify your reference and UTC offset before serving time."
        : "Explicit roles use LinuxPTP. Automatic and boundary ports use clock selection. Hardware boundary ports must share a PHC.";
  } else if (role === "Align once") {
    Object.assign(spec, {
      source: ["Reference", times[0], times],
      target: ["Clock to set", "CLOCK_REALTIME", times],
      tai: ["PHC minus UTC (s)", 37],
      maxStep: ["Maximum step (ns)", 1000000],
    });
    ok = clocks.length > 0;
    msg = "Sets one clock immediately and measures the residual. Select the system and one PHC. Check the time scale and stop other timing jobs first.";
  } else if (role.startsWith("PPS")) {
    const input = role === "PPS input",
      key = input ? "inputs" : "outputs",
      available = inv.clocks.filter((c) => c[key] > 0);
    const clock = available.find((c) => c.id === p.target) || available[0];
    ok = !!clock;
    if (clock) {
      spec.target = ["Clock", clock.id, available.map((c) => c.id)];
      spec.channel = ["Channel (0 to " + (clock[key] - 1) + ")", 0];
      if (clock.pinCount)
        spec.pin = ["Pin (0 to " + (clock.pinCount - 1) + ")", 0];
      if (input) spec.edge = ["Edge", "rising", ["rising", "falling", "both"]];
      else
        Object.assign(spec, {
          period: ["Period (ns, 1 PPS = 1e9)", 1000000000],
          phase: ["Phase from PHC grid (ns)", 0],
          width: ["Width (ns, 0 = default)", 0],
          startSecond: ["First edge PHC seconds (0 = auto)", 0],
          startNsec: ["First edge nanoseconds", 0],
        });
      msg =
        "Confirm the pin mapping, voltage and cable direction. Use a dedicated, unused channel. " +
        clock.pins.map((p) => p.name + " " + p.state).join(", ");
    } else
      msg =
        "No clock on this host advertises " +
        role +
        ". Select a host with an exposed PPS channel.";
  } else {
    Object.assign(spec, {
      source: ["Reference", times[0], times],
      target: ["Destination", times[1], times],
      offset: ["Target minus source (s)", 0],
      hz: ["Rate (Hz)", 2],
      reads: ["Reads per sample", 5],
    });
    msg =
      "Positive offset means the destination is ahead after the configured correction. Bracket is the clock read interval in ns.";
    if (role === "Compare" && inv.cross) {
      spec.method = ["Sampling", "Bracket", ["Bracket", "PTPBox"]];
      if (p.method === "PTPBox") {
        delete spec.reads;
        msg =
          "Cross timestamp two PHCs against one kernel time base. PTPBox uses the precise method where available, then extended timestamps with nine reads. Bracket is the combined read span, not an accuracy bound.";
      }
    }
    if (role === "Discipline") {
      spec.engine = ["Controller", "Studio", ["Studio", "phc2sys"]];
      spec.servo = ["Servo", "PI", native ? ["PI", "LinReg"] : modes];
      if (!native)
        Object.assign(
          spec,
          {
            limit: ["Limit (ppb)", 50000],
            guard: ["Phase guard (ns)", 5000000],
          },
          tuning,
        );
      else if (!p.servo || p.servo === "PI")
        Object.assign(spec, { kp: tuning.kp, ki: tuning.ki });
      msg =
        "Discipline changes clock frequency. Verify time scales and clock ownership first. Studio restores the original frequency at stop. LinuxPTP may leave its last correction applied.";
    }
  }
  $("#configure").innerHTML =
    `<div class="fields">${fields(spec, p)}</div><p>${esc(msg)}</p><button class="full" ${ok ? "" : "disabled"}>Add to plan</button>`;
}
function plan() {
  $("#queue").innerHTML =
    queue
      .map(
        (a, i) =>
          `<div class="row"><b>${esc(a.role)} ${esc(a.method || "")}</b> ${esc(a.source || a.nic)} → ${esc(a.target || a.peer || a.timestamp)}<span class="grow"></span><button data-edit="${i}">Edit</button><button data-cut="${i}">×</button></div>`,
      )
      .join("") || "<p>No pending operations.</p>";
  $("#start").disabled = !queue.length;
  $("#savePlan").disabled = !queue.length;
}
function summary() {
  $("#devices").innerHTML =
    `<h2>${esc(inv.host)} <span class="tag ${inv.control ? "warn" : ""}">${inv.control ? "Control enabled" : "Read only"}</span></h2>
 ${table(inv.clocks.map((c) => ({ Clock: c.id, Driver: c.name, "PPS in": c.inputs, "PPS out": c.outputs, Pins: c.pinCount, "Max ppb": String(c.maxPpb) })))}
 ${table(inv.interfaces.map((n) => ({ Interface: n.id, PHC: n.phc || "None", Link: n.link, Timestamping: n.hardware ? "Hardware" : "Software", "Mb/s": n.speed })))}
 <div class="note">Active timing processes · ${esc(inv.processes.join(", ") || "None detected")}<br>Tools · ${esc(
   Object.keys(inv.tools)
     .filter((k) => inv.tools[k])
     .join(", ") || "None detected",
 )}</div>`;
  $("#host").textContent = inv.host + " · " + inv.clocks.length + " PHCs";
  $("#mode").textContent = inv.control
    ? "Hardware control enabled"
    : "Read-only Linux host · Local processing";
}
function instances() {
  const rows = jobs.map((j) => {
    const d = feeds.get(j.id),
      last = d.rows.at(-1) || {},
      a = j.args;
    const tune = !j.done && a.role === "Discipline" && a.engine === "Studio";
    return `<tr><td>${esc(a.role)} · ${esc(a.servo)}<br><small>${esc(d.name)}</small></td><td>${esc(j.state)}<br>${esc(j.error)}</td><td class="num">${fmt(last.offset ?? last.phase)}</td><td class="num">${fmt(last.freq)}</td><td><div class="row">${["Inspect", "Analyze", "Measure", "Design", ...(!j.done ? [logging.has(j.id) ? "End log" : "Log"] : []), ...(tune ? [j.hold ? "Resume" : "Hold", "Tune"] : []), ...(!j.done && net.includes(a.role) ? ["PMC"] : []), j.done ? "Forget" : "Stop"].map((x) => `<button data-job="${j.id}" data-action="${x}">${x}</button>`).join("")}</div></td></tr>`;
  });
  $("#instances").innerHTML = rows.length
    ? "<table><thead><tr><th>Instance</th><th>State</th><th>Phase ns</th><th>ppb</th><th>Actions</th></tr></thead><tbody>" +
      rows.join("") +
      "</tbody></table>"
    : '<div class="empty">Add an instance to the plan, then review it to start measuring.</div>';
  const d = feeds.get(focus);
  $("#live").hidden = !d;
  if (d) {
    $("#focus").textContent = d.name;
    draw("#livePlot", [
      { name: d.name, data: points(d.rows.slice(-600), $("#liveKey").value) },
    ]);
    $("#recent").textContent = d.rows
      .slice(-10)
      .map((r) => r.message || JSON.stringify(r))
      .join("\n");
  }
}
async function poll() {
  if (!inv || busy) return;
  busy = true;
  try {
    const after = Object.fromEntries(
      jobs.map((j) => [j.id, feeds.get(j.id)?.rows.at(-1)?.seq || 0]),
    );
    jobs = await api("poll", { after });
    for (const j of jobs) {
      let d = feeds.get(j.id);
      if (!d) {
        const a = j.args;
        d = register(
          j.id,
          [a.source || a.nic, a.target].filter(Boolean).join(" → ") +
            " · " +
            j.id.slice(0, 4),
          "Host",
        );
        if (a.method === "PTPBox") d.name += " · PTPBox";
        d.args = a;
        focus = j.id;
      }
      d.active = !j.done;
      if (j.rows[0]?.seq > (after[j.id] || 0) + 1)
        log({
          event: "Gap",
          name: d.name,
          message: "Some host samples were skipped",
        });
      for (const r of j.rows) {
        push(d, r);
        if (logging.has(j.id))
          log({
            event: "Host sample",
            session: j.id,
            name: d.name,
            sample: r.seq,
            epochMs: r.t,
            value: r.offset ?? r.phase,
            ...r,
          });
        else if (r.message || d.state !== r.state)
          log({
            event: r.state || "Host",
            name: d.name,
            message: r.message || r.state,
            sample: r.seq,
          });
        d.state = r.state;
      }
      if (j.done) logging.delete(j.id);
    }
    for (const d of feeds.values())
      if (d.kind === "Host" && !jobs.some((j) => j.id === d.id))
        d.active = false;
    if (!$("#hostpage").hidden) instances();
    $("#mode").textContent =
      (inv.control ? "Control enabled" : "Read only") +
      " · " +
      jobs.filter((j) => !j.done).length +
      " running on " +
      inv.host;
  } catch (e) {
    inv = null;
    $("#host").textContent = "Reconnect";
    $("#mode").textContent =
      "Connection lost. Check the host before restarting.";
    for (const d of feeds.values()) if (d.kind === "Host") d.active = false;
    note(e);
  } finally {
    busy = false;
  }
}
async function refresh() {
  try {
    inv = await api("inventory");
    summary();
    editor();
    plan();
    await poll();
  } catch (e) {
    inv = null;
    $("#host").textContent = "Offline · retry";
    $("#mode").textContent = "Offline · Simulation and replay";
    $("#devices").textContent = e.message;
    $("#configure").textContent =
      "Connect a Linux timing host to configure instances.";
  }
}
export function host() {
  $("#hostpage").innerHTML =
    `<div class="row"><h1>Clocks & ports</h1><span class="grow"></span><button id="compareAll">Plan all comparisons</button><button id="again">Refresh inventory</button><button class="danger" id="halt">Stop all host jobs</button></div>
 <div class="split"><div><div class="card"><h2>New instance</h2><form id="configure"></form></div>
 <div class="card"><h2>Launch plan</h2><div id="queue"></div><div class="row"><button id="importPlan">Open</button><button id="savePlan">Save</button><button id="start" class="primary">Review plan</button></div></div></div>
 <div><div class="card" id="devices"></div><div class="card"><h2>Instances</h2><p>Jobs continue while the bridge runs. Closing a tab does not stop them.</p><div id="instances"></div></div>
 <div class="card" id="live" hidden><div class="row"><h2 id="focus"></h2><select id="liveKey">${options(["offset", "freq", "phase", "delay", "interval", "bracket", "innovation", "estimate", "sigma"])}</select></div><div class="chart" id="livePlot"></div><pre id="recent"></pre></div>
 <form class="card" id="retune" hidden></form></div></div>`;
  on("#host", () => {
    nav("hostpage");
    return refresh();
  });
  on("#again", refresh);
  on("#compareAll", () => {
    if (!inv?.clocks.length)
      throw Error("Connect a host with hardware clocks.");
    const ids = inv.clocks.map((c) => c.id);
    if (ids.length > 6)
      throw Error(
        "Select a subset of clocks manually on hosts with more than six PHCs.",
      );
    const pairs = ids.map((target) => ({
      role: "Compare",
      source: "CLOCK_REALTIME",
      target,
      hz: 10,
    }));
    for (const [i, source] of ids.entries())
      for (const target of ids.slice(i + 1))
        pairs.push({ role: "Compare", source, target, hz: 10 });
    if (inv.cross && ids.length === 2)
      pairs.push({
        role: "Compare",
        source: ids[0],
        target: ids[1],
        method: "PTPBox",
        hz: 10,
      });
    queue.push(...pairs);
    plan();
  });
  on(
    "#configure",
    (e) => {
      if (
        ["role", "engine", "servo", "target", "method"].includes(e.target.name)
      ) {
        let p = read("#configure");
        editor(e.target.name === "role" ? { role: p.role } : p);
      }
    },
    "change",
  );
  on(
    "#configure",
    (e) => {
      e.preventDefault();
      queue.push(read("#configure"));
      plan();
    },
    "submit",
  );
  on("#queue", (e) => {
    const { edit, cut } = e.target.dataset;
    if (edit != null) editor(queue.splice(+edit, 1)[0]);
    if (cut != null) queue.splice(+cut, 1);
    plan();
  });
  on("#savePlan", () => json("launch-plan", queue));
  on("#importPlan", () =>
    file(".json", (txt) => {
      const q = JSON.parse(txt);
      if (
        !Array.isArray(q) ||
        q.length > 24 ||
        q.some((x) => !inv.roles.includes(x.role))
      )
        throw Error("Invalid plan");
      queue = q;
      plan();
    }),
  );
  on("#start", async () => {
    const p = await api("plan", { jobs: queue });
    if (
      await review(
        "Review " + inv.host,
        JSON.stringify({ instances: p.configs, commands: p.commands }, null, 2),
        p.configs.some((a) => a.role === "Align once")
          ? "This immediately steps the selected destination clock. Stopping the job cannot undo a time step."
          : p.configs.some((a) => a.role !== "Compare")
          ? "These operations can change local time, drive pins or affect other network clocks. Confirm port ownership and cabling."
          : "Compare reads clock values only. No adjustments will be applied.",
        "Start instances",
      )
    ) {
      await api("start", { ticket: p.ticket });
      queue = [];
      plan();
      await poll();
    }
  });
  on("#halt", async () => {
    if (
      await review(
        "Stop all Studio jobs?",
        jobs
          .filter((j) => !j.done)
          .map((j) => feeds.get(j.id).name)
          .join("\n"),
      )
    )
      await api("stopAll");
  });
  on("#instances", async (e) => {
    const { job: id, action } = e.target.dataset;
    if (!id) return;
    const j = jobs.find((j) => j.id === id);
    focus = id;
    if (action === "Log" || action === "End log") {
      if (logging.has(id)) logging.delete(id);
      else logging.add(id);
      log({ name: feeds.get(id).name, event: action });
      return instances();
    }
    if (action === "Inspect") return instances();
    if (action === "Measure") return nav("measure", id);
    if (action === "Analyze" || action === "Design")
      return nav(
        action === "Analyze" ? "charts" : "design",
        id,
        j.args.role === "PPS input" ? "phase" : "offset",
      );
    if (action === "PMC")
      return review("PTP management data", await api("pmc", { id }));
    if (action === "Tune") {
      config = id;
      $("#retune").hidden = false;
      $("#retune").innerHTML =
        `<h2>Tune ${esc(feeds.get(id).name)}</h2><div class="fields">${fields({ servo: ["Servo", "PI", inv.servos.slice(1)], ...tuning }, j.args)}</div><button>Review tuning</button>`;
      $("#retune").scrollIntoView();
      return;
    }
    if (action === "Hold" || action === "Resume") {
      if (await review(action + " clock discipline?", feeds.get(id).name))
        await api("hold", { id, value: action === "Hold" });
    } else await api(action.toLowerCase(), { id });
    await poll();
  });
  on("#retune", async (e) => {
    e.preventDefault();
    const tuning = read("#retune");
    if (
      await review(
        "Apply live tuning?",
        JSON.stringify(tuning, null, 2),
        "The estimator will restart with the current correction.",
      )
    ) {
      await api("tune", { id: config, tuning });
      $("#retune").hidden = true;
    }
  });
  refresh();
  setInterval(poll, 750);
}
export function nativeHost() {
  return {
    host: inv?.host || "",
    clocks: inv?.clocks.length || 0,
    running: jobs.filter((j) => !j.done).length,
  };
}
