import {
  $,
  all,
  on,
  safe,
  esc,
  fields,
  options,
  read,
  api,
  register,
  nav,
  post,
  review,
  save,
  json,
  push,
} from "./ui.mjs";
import { log } from "./records.mjs";
let stick,
  abort,
  sdk,
  connected = false,
  run = 0;
const v3 = {
  model: "TimeStick3",
  chip: "AX88279A",
  hardwareRevision: "V3",
  imageABI: "tstk-rv32-app-v2",
  updaterABI: 2,
  bootloaderABI: 1,
  releaseCounter: 0,
};
async function get(q) {
  const r = await post(q, "/firmware");
  if (!r.ok) throw Error((await r.json()).error);
  return new Uint8Array(await r.arrayBuffer());
}
function firmware() {
  $("#updates").innerHTML =
    `<h2>ISPCS firmware</h2><p>Browse the signed V3 catalog or check the connected unit. Downloads are verified locally. Install with the ISPCS updater.</p>
 <div class="fields">${fields({ profile: ["Identity", "Browse V3", ["Browse V3", "Connected stick"]], channel: ["Channel", "stable", ["stable", "beta"]], purpose: ["Image", "Persistent", ["Persistent", "Temporary RAM"]] })}</div>
 <div class="row"><button id="check">Check releases</button><button id="pull" disabled>Verify & download</button></div><pre id="releases">Waiting for catalog query.</pre>`;
  const info = $("#releases"),
    pull = $("#pull");
  let request,
    version = 0;
  $("#updates").onchange = () => {
    version++;
    pull.disabled = true;
    request = null;
    info.textContent = "Check releases for the selected device.";
  };
  on("#check", async () => {
    const token = ++version;
    pull.disabled = true;
    info.textContent = "Checking catalog…";
    try {
      const { profile, channel, purpose } = read("#updates"),
        ram = purpose === "Temporary RAM",
        preview = profile === "Browse V3";
      let device = v3;
      if (!preview) {
        if (!connected) throw Error("Connect the Time Stick first.");
        const status = await stick.firmwareInfo();
        if (status.status !== "available") throw Error(status.reason);
        device = status.device;
      } else if (ram)
        throw Error("Use an identified device with a signed RAM target.");
      if (ram && !device.signedRAMSupported)
        throw Error(
          "No verified RAM target was returned by this firmware. Use the ISPCS app.",
        );
      const fw = await import("/firmware.mjs");
      const result = await fw.check(get, device, channel, ram);
      if (token !== version) return;
      const digest = result.recommended?.packageSHA256;
      info.textContent = [
        preview
          ? "Catalog only. Device eligibility is unknown."
          : "Current version " + device.imageVersion,
        ...result.available.map((v) => "Version " + v.manifest.imageVersion),
        digest ? "Recommended SHA-256\n" + digest : "No eligible update",
        "Rejected entries " + (result.rejectedEntries || 0),
      ].join("\n");
      if (digest) {
        request = { fw, device, channel, ram, digest };
        pull.disabled = false;
      }
    } catch (e) {
      if (token === version) info.textContent = e.message;
    }
  });
  on("#pull", async () => {
    const { fw, device, channel, ram, digest } = request,
      token = version;
    pull.disabled = true;
    try {
      const bytes = await fw.pull(get, device, channel, ram, digest);
      if (token !== version) return;
      save("TimeStick3-" + digest + ".bin", bytes, "application/octet-stream");
      info.textContent +=
        "\nSignature, digest and payload verified. " + bytes.length + " bytes.";
      log({ event: "Verified download", source: "ISPCS", message: digest });
    } finally {
      if (token === version) pull.disabled = false;
    }
  });
}
function buttons() {
  for (const b of all("#stickpage [data-device]")) b.disabled = !connected;
  $("#pair").disabled = connected || !$("#ports").value;
  $("#scan").disabled = connected;
  $("#dashboard").disabled = connected;
}
async function stream(signal) {
  const traces = {};
  try {
    for await (const event of stick.events({ signal })) {
      if (event.type === "gap") {
        log({ event: "Gap", source: event.stream, value: event.missed });
        continue;
      }
      const r = event.record || event.sample,
        d = (traces[event.type] ??= register(
          "stick" + run + event.type,
          event.type + " #" + run,
          "Time Stick",
          [],
          true,
        ));
      const phase = event.sample
        ? ((r.nanoseconds + 5e8) % 1e9) - 5e8
        : undefined;
      const row = {
        ...r,
        t: Date.now(),
        seq: (d.rows.at(-1)?.seq || 0) + 1,
        offset: r.offsetNanoseconds ?? phase,
        delay: r.meanPathDelayNanoseconds,
        freq: r.acknowledgedCorrectionPPB,
        phase,
      };
      push(d, row);
      $("#sample").textContent = JSON.stringify(row, null, 2);
      $("#stickTrace").disabled = false;
      $("#stickTrace").onclick = () => nav("charts", d.id);
    }
  } finally {
    for (const d of Object.values(traces)) d.active = false;
  }
}
export function instruments(f) {
  $("#stickpage").innerHTML =
    `<h1>Time Stick</h1><p>Connect over local USB MIDI in Chrome or Edge. Stop the active session before changing tools.</p><div class="split">
 <div><div id="connection" class="card"></div><div id="updates" class="card">Prepare the ISPCS firmware verifier for updates.</div></div>
 <div class="card" id="controlStick">Prepare the Time Stick SDK to enable device control.</div></div><div id="dash"></div>`;
  if (f.firmware) firmware();
  if (f.stick) {
    $("#connection").innerHTML =
      `<h2>USB connection</h2><div class="row"><button id="scan">Find devices</button><select id="ports"></select><button id="pair">Connect</button><button data-device id="unpair">Disconnect</button></div><p id="identity">No active session</p><button id="dashboard">Open ISPCS dashboard</button>`;
    $("#controlStick").innerHTML =
      `<h2>PTP engine</h2><div id="optionsStick" class="fields">${fields({ role: ["Role", "follower", ["follower", "grandmaster", "automatic"]], domain: 0, rate: ["Rate (Hz)", 1, [1, 2, 4]], servo: ["Servo", "onboard", ["onboard", "pi", "adaptive", "linreg", "kalman"]] })}</div>
 <details><summary>Host servo parameters</summary><div class="fields" id="stickParams"></div></details>
 <div class="row"><button data-device id="startStick" class="primary">Start</button><button id="stopStick" data-device>Stop</button><button id="reportStick" data-device>Run report</button><button id="csvStick" data-device>Measurement CSV</button></div>
 <h2>PPS routing</h2><div class="fields" id="ppsOpts">${fields({ mode: ["Direction", "off", ["off", "input", "output"]], connector: ["Connector", "ufl", ["ufl", "gnss-header"]], edge: ["Edge", "rising", ["rising", "falling"]] })}</div>
 <div class="row"><button data-device id="routeStick">Apply routing</button><button data-device id="ppsCsv">PPS CSV</button><button id="stickTrace" disabled>Analyze latest stream</button></div><pre id="sample">Waiting for telemetry.</pre>`;
    buttons();
    on("#dashboard", () => {
      if ($("#console")) {
        if (
          confirm(
            "Stop any running hardware session in the dashboard first. Close dashboard?",
          )
        ) {
          $("#dash").replaceChildren();
          $("#dashboard").textContent = "Open ISPCS dashboard";
          buttons();
        }
        return;
      }
      $("#scan").disabled = $("#pair").disabled = true;
      $("#dashboard").textContent = "Close dashboard";
      $("#dash").innerHTML =
        '<iframe title="ISPCS dashboard" id="console" allow="midi" src="/stick/index.html"></iframe>';
      $("#dash").scrollIntoView();
    });
    on("#scan", async () => {
      sdk = await import("/stick/timestick-api.js");
      stick = await sdk.requestTimeStick();
      const list = await stick.list();
      $("#ports").innerHTML = options(
        Object.fromEntries(list.map((s) => [s.id, s.name])),
      );
      $("#identity").textContent = list.length + " MIDI sources detected";
      const params = { ...sdk.defaultServoConfig };
      delete params.kind;
      $("#stickParams").innerHTML = fields(params);
      buttons();
    });
    on("#pair", async () => {
      await stick.connect(Number($("#ports").value));
      connected = true;
      buttons();
      run++;
      abort = new AbortController();
      $("#identity").textContent =
        "Connected · " + $("#ports").selectedOptions[0].textContent;
      if (f.firmware) {
        $("#updates [name=profile]").value = "Connected stick";
        $("#updates").onchange();
      }
      safe(stream)(abort.signal);
    });
    on("#unpair", async () => {
      await stick.disconnect();
      abort.abort();
      connected = false;
      $("#ports").replaceChildren();
      buttons();
      $("#identity").textContent = "Disconnected";
      $("#updates").onchange?.();
    });
    on("#startStick", async () => {
      const p = read("#optionsStick");
      p.rate = Number(p.rate);
      p.servo = sdk.servoConfig(
        p.servo,
        p.servo === "onboard" ? {} : read("#stickParams"),
      );
      if (
        await review(
          "Start Time Stick?",
          JSON.stringify(p, null, 2),
          "This can change the device clock or announce time to the network.",
        )
      ) {
        await stick.start(p);
        $("#identity").textContent = "Started · " + p.role;
      }
    });
    on("#stopStick", async () => {
      await stick.stop();
      $("#identity").textContent = "Stopped";
    });
    on("#routeStick", async () => {
      let p = read("#ppsOpts");
      if (p.mode === "off") p = { mode: "off" };
      if (
        await review(
          "Set PPS?",
          JSON.stringify(p, null, 2),
          "Check electrical limits and ensure no other source drives this connector.",
        )
      )
        await stick.setPPS(p);
    });
    on("#reportStick", () => json("time-stick", stick.report()));
    on("#csvStick", () =>
      save("time-stick.csv", stick.measurementsCSV(), "text/csv"),
    );
    on("#ppsCsv", () => {
      const data = stick.ppsCSV();
      if (!data) throw Error("Waiting for PPS input");
      save("pps.csv", data, "text/csv");
    });
  }
  $("#boxpage").innerHTML =
    `<div class="bar"><strong>PTPBox</strong><input id="agent" class="grow" value="${esc(f.agent)}" aria-label="PTPBox agent"><button id="launch" ${f.box ? "" : "disabled"}>Open console</button></div>
 <div id="boxInfo" class="card"><h2>Cascade experiments</h2><p>Use a trusted PTPBox agent, preferably over an SSH tunnel. This is a separate controller with its own permissions. It can move interfaces into network namespaces and adjust clocks independently of Studio. Avoid shared ports and management interfaces.</p><p>${f.box ? "The bundled standalone console can also run its local demos." : "Run prepare.py with PTPBox to install the console."}</p></div>`;
  if (f.observer) {
    $("#agent").readOnly = true;
    $("#boxpage .bar").insertAdjacentHTML(
      "afterbegin",
      '<span class="tag">SSH observer · Read only</span>',
    );
    $("#boxInfo").innerHTML =
      "<h2>Hardware clock observer</h2><p>Open the console to inspect Linux host telemetry. Choose Stream PHCs to use these measurements in Designer and Analyzer.</p><p>BC1 is the first PHC. Subsequent labels follow device order. The labels describe the comparison order. No boundary clocks or grandmaster are configured by the observer.</p>";
  }
  boxFeed(f.agent);
  on("#launch", () => {
    const agent = new URL($("#agent").value);
    if (
      !["http:", "https:"].includes(agent.protocol) ||
      agent.username ||
      agent.password ||
      agent.search ||
      agent.hash
    )
      throw Error("Use a trusted HTTP(S) endpoint without credentials");
    const url = new URL("/standalone/index.html", location.href);
    url.port = String(Number(location.port) + 1);
    if (f.observer) url.searchParams.set("observer", "1");
    url.searchParams.set("agent", agent.href.replace(/\/$/, ""));
    const frame = document.createElement("iframe");
    frame.title = "PTPBox console";
    frame.src = url;
    $("#boxInfo").replaceWith(frame);
    $("#launch").disabled = $("#agent").disabled = true;
  });
}

function boxFeed(agent) {
  $("#boxpage .bar").insertAdjacentHTML(
    "beforeend",
    '<button id="telemetry">Stream PHCs</button><span id="streamState" class="mono"></span>',
  );
  let token = 0,
    active = false;
  const status = $("#streamState");
  on("#telemetry", async () => {
    token++;
    if (active) {
      active = false;
      $("#telemetry").textContent = "Stream PHCs";
      status.textContent = "Paused";
      return;
    }
    if ($("#agent").value !== agent)
      throw Error(
        "For PHC streaming, set this endpoint with --agent when launching the bridge.",
      );
    const generation = token,
      records = new Map();
    let since = 0;
    active = true;
    $("#telemetry").textContent = "Stop stream";
    status.textContent = "Connecting";
    try {
      while (active && token === generation) {
        const clocks = await api("phc", { since });
        if (token !== generation) break;
        for (const clock of clocks) {
          const rows = clock.samples?.length
            ? clock.samples
            : [clock.measurement];
          for (const r of rows) {
            if (
              !r?.valid ||
              !Number.isFinite(r.offset_ns) ||
              !Number.isFinite(r.observed_at)
            )
              continue;
            let d = records.get(clock.id);
            if (!d) {
              d = register(
                crypto.randomUUID(),
                String(clock.id),
                "PTPBox",
                [],
                true,
              );
              records.set(clock.id, d);
            }
            if ((d.rows.at(-1)?.t ?? 0) >= r.observed_at * 1000) continue;
            push(d, {
              t: r.observed_at * 1000,
              seq: (d.rows.at(-1)?.seq || 0) + 1,
              offset: r.offset_ns,
              hop: r.previous_hop_offset_ns,
              bracket: r.read_span_ns,
              uncertainty: r.comparison_uncertainty_ns,
            });
            since = Math.max(since, r.observed_at);
          }
        }
        status.textContent = records.size + " PHCs";
        await new Promise((resolve) => setTimeout(resolve, 800));
      }
    } finally {
      for (const d of records.values()) d.active = false;
      if (token === generation) {
        active = false;
        $("#telemetry").textContent = "Stream PHCs";
        status.textContent = "Stopped";
      }
    }
  });
}
export const deviceConnected = () => connected || !!$("#console");
