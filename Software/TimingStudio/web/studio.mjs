import "./native-io.mjs";
import { $, all, api, nav, note } from "./ui.mjs";
import { initDesign, monitor, paint } from "./design.mjs";
import { records } from "./records.mjs";
import { host } from "./host.mjs";
import { instruments } from "./instruments.mjs";
import { measurements } from "./measure.mjs";
const pages = {
  design: "Designer",
  hostpage: "Clocks & ports",
  bench: "Servo lab",
  charts: "Analyzer",
  logs: "Logbook",
  stickpage: "Time Stick",
  boxpage: "PTPBox",
  measure: "Measurements",
};
for (const [id, name] of Object.entries(pages)) {
  const b = document.createElement("button");
  b.textContent = name;
  b.dataset.page = id;
  b.onclick = () => nav(id);
  $("#nav").append(b);
}
window.addEventListener("navigate", ({ detail: { page, id, key } }) => {
  for (const el of all("main>section")) el.hidden = el.id !== page;
  for (const b of all("#nav button"))
    b.classList.toggle("active", b.dataset.page === page);
  if (page === "design") {
    if (id) monitor(id, key);
    paint();
  }
});
window.addEventListener("unhandledrejection", (e) => note(e.reason));
initDesign();
nav("design");
const features = await api("features");
records(features);
instruments(features);
host();
measurements();
if (new URLSearchParams(location.search).has("native")) {
  const { mountNative } = await import("./native.mjs");
  mountNative(pages);
}
