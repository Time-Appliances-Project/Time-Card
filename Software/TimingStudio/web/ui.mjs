export const $ = (s) => document.querySelector(s),
  all = (s) => [...document.querySelectorAll(s)];
export const esc = (v) =>
  String(v ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
export const fmt = (x) =>
  Number.isFinite(x) ? String(+x.toPrecision(5)) : "·";
let timer;
export function note(e) {
  const b = $("#banner");
  b.textContent = e.message || String(e);
  b.hidden = false;
  clearTimeout(timer);
  timer = setTimeout(() => (b.hidden = true), 5500);
}
export const safe =
  (f) =>
  async (...args) => {
    try {
      await f(...args);
    } catch (e) {
      if (e.name !== "AbortError") note(e);
    }
  };
export const on = (s, f, event = "click") =>
  $(s).addEventListener(event, safe(f));
export async function review(
  title,
  details,
  warning = "",
  button = "Continue",
) {
  let d = $("#review");
  $("#review h2").textContent = title;
  $("#review pre").textContent = details;
  $("#review p").textContent = warning;
  $("#confirm").textContent = button;
  d.returnValue = "";
  d.showModal();
  return new Promise(
    (resolve) => (d.onclose = () => resolve(d.returnValue === "yes")),
  );
}
export const post = (body, path = "/api") =>
  fetch(path, {
    method: "POST",
    headers: { "X-Studio": "timing", "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
export async function api(op, data = {}) {
  const r = await post({ ...data, op }),
    b = await r.json();
  if (!r.ok || b.error) throw Error(b.error || r.statusText);
  return op === "features" ? b : b.result;
}
export function options(values, v) {
  return (
    Array.isArray(values) ? values.map((a) => [a, a]) : Object.entries(values)
  )
    .map(
      ([id, n]) =>
        `<option value="${esc(id)}" ${String(v) === String(id) ? "selected" : ""}>${esc(n)}</option>`,
    )
    .join("");
}
export const pretty = (k) =>
  k.replace(/([a-z])([A-Z])/g, "$1 $2").replace(/^./, (c) => c.toUpperCase());
export function fields(spec, values = {}) {
  return Object.entries(spec)
    .map(([k, entry]) => {
      const [name, def, choices] = Array.isArray(entry)
        ? entry
        : [pretty(k), entry];
      const value = values[k] ?? def;
      return `<label>${esc(name)}${choices ? `<select name="${esc(k)}">${options(choices, value)}</select>` : `<input name="${esc(k)}" type="${typeof def === "number" ? "number" : "text"}" step="any" value="${esc(value)}" required>`}</label>`;
    })
    .join("");
}
export function read(s) {
  return Object.fromEntries(
    all(s + " [name]")
      .filter((i) => !i.disabled)
      .map((i) => [i.name, i.type === "number" ? i.valueAsNumber : i.value]),
  );
}
export function save(name, body, mime = "application/json") {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([body], { type: mime }));
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 5000);
}
export const json = (name, data) =>
  save(name + ".json", JSON.stringify(data, null, 2));
export function csv(data) {
  const keys = [...new Set(data.flatMap((r) => Object.keys(r)))];
  const quote = (x) =>
    '"' +
    (typeof x === "string" && /^\s*[=+\-@\t\r]/.test(x) ? "'" : "") +
    String(x ?? "").replaceAll('"', '""') +
    '"';
  return [keys, ...data.map((r) => keys.map((k) => r[k]))]
    .map((row) => row.map(quote).join(","))
    .join("\r\n");
}
export function file(accept, use) {
  const input = $("#upload");
  input.accept = accept;
  input.value = "";
  input.onchange = safe(async () => {
    const f = input.files[0];
    if (!f) return;
    if (f.size > 32000000) throw Error("File exceeds 32 MB");
    await use(await f.text(), f.name);
  });
  input.click();
}
export const feeds = new Map();
export function register(id, name, kind, rows = [], active = false) {
  const data = { id, name, kind, rows, active };
  feeds.set(id, data);
  changed();
  return data;
}
export const changed = () => window.dispatchEvent(new Event("sources"));
export const nav = (page, id, key, plot) =>
  window.dispatchEvent(
    new CustomEvent("navigate", { detail: { page, id, key, plot } }),
  );
export function push(d, row, max = 30000) {
  d.rows.push(row);
  if (d.rows.length > max) d.rows.splice(0, Math.ceil(max * 0.05));
}
export const palette = [
  "#64e1be",
  "#65b4ff",
  "#f6bc73",
  "#c59af7",
  "#fb8299",
  "#8bdaff",
  "#d6df73",
  "#fb9dc8",
];
