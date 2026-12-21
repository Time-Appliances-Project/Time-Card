import { fmt } from "./ui.mjs";
import { unit } from "./metrology.mjs";

// Local PDF with raster pages so channel labels in any installed script render consistently.
function encode(pages) {
  const output = [],
    offsets = [0];
  let length = 0;
  function add(val) {
    const bytes = typeof val === "string" ? new TextEncoder().encode(val) : val;
    output.push(bytes);
    length += bytes.length;
  }
  function object(id, body, bytes) {
    offsets.push(length);
    add(`${id} 0 obj\n<< ${body}`);
    if (bytes) {
      add(` /Length ${bytes.length} >>\nstream\n`);
      add(bytes);
      add("\nendstream");
    } else add(" >>");
    add("\nendobj\n");
  }
  add("%PDF-1.4\n");
  object(1, "/Type /Catalog /Pages 2 0 R");
  object(
    2,
    `/Type /Pages /Count ${pages.length} /Kids [${pages.map((_, i) => 3 + i * 3 + " 0 R").join(" ")}]`,
  );
  pages.forEach((pic, i) => {
    const id = 3 + i * 3;
    object(
      id,
      `/Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /XObject << /P ${id + 2} 0 R >> >> /Contents ${id + 1} 0 R`,
    );
    object(
      id + 1,
      "",
      new TextEncoder().encode("q 612 0 0 792 0 0 cm /P Do Q"),
    );
    object(
      id + 2,
      "/Type /XObject /Subtype /Image /Width 1224 /Height 1584 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode",
      pic,
    );
  });
  const xref = length;
  add(`xref\n0 ${offsets.length}\n0000000000 65535 f \n`);
  for (const x of offsets.slice(1))
    add(String(x).padStart(10, "0") + " 00000 n \n");
  add(
    `trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`,
  );
  return new Blob(output, { type: "application/pdf" });
}
export function reportPdf(s, plot) {
  const paper = document.createElement("canvas");
  paper.width = 1224;
  paper.height = 1584;
  const c = paper.getContext("2d"),
    pages = [];
  const ink = "#132841",
    teal = "#087365",
    gray = "#516780";
  function text(x, y, v, px = 22, color = ink, width = 1096, bold = false) {
    c.fillStyle = color;
    c.font = (bold ? "bold " : "") + px + "px sans-serif";
    c.fillText(String(v), x, y, width);
  }
  function begin(header) {
    c.fillStyle = "#fff";
    c.fillRect(0, 0, 1224, 1584);
    c.fillStyle = ink;
    c.fillRect(0, 0, 1224, 98);
    text(
      64,
      62,
      "TIME CARD STUDIO    /    MEASUREMENTS",
      24,
      "white",
      800,
      true,
    );
    text(960, 62, s.origin, 22, "#81fadd", 205, true);
    text(64, 173, header, 40, ink, 1070, true);
    text(64, 223, s.channel, 25, teal, 1050, true);
    text(64, 264, "Reference  •  " + s.reference, 22, gray);
  }
  function finish() {
    c.fillStyle = "#d5dfe5";
    c.fillRect(64, 1476, 1096, 2);
    text(64, 1525, "Engineering evaluation   /   " + s.created, 19, gray);
    text(1100, 1525, pages.length + 1, 21, ink);
    pages.push(
      Uint8Array.from(
        atob(paper.toDataURL("image/jpeg", 0.94).split(",")[1]),
        (b) => b.charCodeAt(0),
      ),
    );
  }
  begin(s.test);
  text(
    64,
    332,
    s.metric + "  ·  " + s.unit + "  /  " + s.view,
    29,
    ink,
    735,
    true,
  );
  text(
    870,
    332,
    s.status,
    25,
    s.status === "FAIL" ? "#ac244f" : teal,
    276,
    true,
  );
  const h = Math.min(420, (1096 * plot.height) / plot.width);
  c.fillStyle = "#0d141e";
  c.fillRect(64, 362, 1096, 420);
  c.drawImage(plot, 64, 362 + (420 - h) / 2, 1096, h);
  text(64, 818, s.lines.map((l) => l.name).join("   /   "), 19, gray);
  let i = 0;
  for (const [k, v] of Object.entries(s.stats)) {
    const x = 64 + (i % 2) * 560,
      y = 880 + Math.floor(i / 2) * 56;
    text(x, y, k, 21, gray, 310);
    text(x + 320, y, fmt(v), 23, ink, 197, true);
    i++;
  }
  text(
    64,
    1340,
    "Acquisition interval (ms)   " + s.first + " to " + s.last,
    20,
    gray,
  );
  text(64, 1396, s.warnings.join("  •  ") || "No sampling warnings.", 21, teal);
  text(
    64,
    1440,
    "Limits apply to the primary trace over its retained window. Plot zoom does not change checks.",
    19,
    gray,
  );
  finish();
  begin("Limits and test conditions");
  let y = 320;
  function line(v, color = ink, bold = false) {
    if (y > 1430) {
      finish();
      begin("Test conditions continued");
      y = 320;
    }
    text(64, y, v, 22, color, 1096, bold);
    y += 42;
  }
  line("Engineering limits   /   " + s.status, teal, true);
  if (!s.checks.length) line("No limits were applied.");
  for (const q of s.checks) {
    line(
      `${q.name}   ·   ${q.status}   /   ${q.tested} tested   /   ${q.violations.length} exceeded   /   margin ${fmt(q.margin)} ${unit(q.key)}`,
    );
  }
  for (const [key, v] of Object.entries(s.limits))
    line(
      key +
        (["rpp", "fpp"].includes(key) ? "   x ≥ " : "   |x| ≤ ") +
        v +
        " " +
        unit(key),
      gray,
    );
  for (const mask of s.curves) {
    for (let i = 0; i < mask.points.length; i += 5)
      line(
        mask.name +
          "  ·  " +
          mask.key +
          "   " +
          mask.points
            .slice(i, i + 5)
            .map(([t, v]) => t + "s / " + v)
            .join("    "),
        gray,
      );
  }
  line("Processing", teal, true);
  const a = s.settings;
  line(
    `Bias ${a.bias} ns   /   first-order corner ${a.cutoff} Hz   /   ${a.tail ? a.tail + " s" : "all retained samples"}`,
  );
  line(
    `Packet selection   ${a.selection}   /   ${a.window} s   /   ${a.percent}%   /   band ${a.band} ns`,
  );
  line(
    "Two-way TE assumes symmetric paths. Software timestamps include host latency.",
    gray,
  );
  line(
    "This report does not establish traceability or standards compliance.",
    gray,
  );
  if (s.series.mtie) {
    line(
      "Observation interval   /   MTIE   /   TDEV   /   MATIE   /   MAFE",
      teal,
      true,
    );
    s.series.mtie.forEach(([tau, v], i) => {
      const entry = (k, u) =>
        s.series[k]?.[i] ? fmt(s.series[k][i][1]) + " " + u : "n/a";
      line(
        [
          fmt(tau) + " s",
          fmt(v) + " ns",
          entry("tdev", "ns"),
          entry("matie", "ns"),
          entry("mafe", "ppb"),
        ].join("     /     "),
      );
    });
  }
  if (s.notes) {
    line("Operator notes", teal, true);
    for (const l of s.notes.split(/\n/))
      for (const part of l.match(/.{1,85}/gu) || []) line(part);
  }
  finish();
  return encode(pages);
}
