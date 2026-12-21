import { $, feeds, nav, register, push, changed } from "./ui.mjs";
import { nativeHost } from "./host.mjs";
import { diskActive } from "./records.mjs";
import { deviceConnected } from "./instruments.mjs";
export function mountNative(pages) {
  const send = (payload) => {
    if (window.webkit?.messageHandlers?.timing)
      window.webkit.messageHandlers.timing.postMessage(payload);
    else window.chrome?.webview?.postMessage(payload);
  };
  document.body.classList.add("embedded");
  let page = "design",
    stream,
    received = 0,
    draft;
  const report = () => {
    if (stream?.active && performance.now() - received > 10000) {
      stream.active = false;
      changed();
    }
    const { host, clocks, running } = nativeHost();
    const live = [...feeds.values()].filter((x) => x.active && x.rows.length);
    const recent = live
      .map((x) => ({
        name: x.name,
        offset: x.rows.at(-1).offset ?? x.rows.at(-1).phase ?? null,
      }))
      .find((x) => Number.isFinite(x.offset));
    const data = {
      kind: "status",
      page,
      host,
      clocks,
      running,
      recording: diskActive(),
      device: deviceConnected(),
      label: recent?.name || "",
      value: recent?.offset ?? null,
      mode: $("#mode").textContent,
    };
    send(data);
    const value = localStorage.getItem("studio-draft");
    if (value && draft !== value) {
      draft = value;
      send({ kind: "draft", text: value });
    }
  };
  window.addEventListener("navigate", (e) => {
    page = e.detail.page;
    report();
  });
  window.studio = Object.freeze({
    select(id) {
      if (Object.hasOwn(pages, id)) {
        if (page !== id) nav(id);
        else report();
      }
    },
    halt() {
      nav("hostpage");
      $("#halt").click();
    },
    compare() {
      nav("hostpage");
      $("#compareAll").click();
    },
    sample(row) {
      if (!Number.isFinite(row.t) || !Number.isFinite(row.offset)) return;
      if (!stream || stream.name !== row.name) {
        if (stream) stream.active = false;
        stream = register(crypto.randomUUID(), row.name, "Studio", [], true);
      }
      received = performance.now();
      if (!stream.active) {
        stream.active = true;
        changed();
      }
      push(stream, { ...row, seq: (stream.rows.at(-1)?.seq || 0) + 1 });
    },
  });
  report();
  setInterval(report, 1000);
}
