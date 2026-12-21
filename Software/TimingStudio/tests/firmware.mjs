import { check, pull } from "../vendor/firmware.mjs";
import assert from "node:assert/strict";
let origin = "http://127.0.0.1:18420";
let get = async (q) => {
  let res = await fetch(origin + "/firmware", {
    method: "POST",
    headers: { Origin: origin, "X-Studio": "timing" },
    body: JSON.stringify(q),
  });
  if (!res.ok) throw Error(await res.text());
  return new Uint8Array(await res.arrayBuffer());
};
const device = {
  model: "TimeStick3",
  chip: "AX88279A",
  hardwareRevision: "V3",
  imageABI: "tstk-rv32-app-v2",
  updaterABI: 2,
  bootloaderABI: 1,
  releaseCounter: 0,
};
const current = await check(get, device);
console.log(
  "ISPCS catalog",
  current.available.map((r) => r.manifest.imageVersion),
  current.rejectedEntries,
);
assert.ok(current.recommended);
const hash = current.recommended.packageSHA256;
let bytes = await pull(get, device, "stable", false, hash);
console.log("Verified persistent package", hash, bytes.length);
await assert.rejects(
  pull(
    async (q) => (q.digest ? new Uint8Array(bytes.length) : get(q)),
    device,
    "stable",
    false,
    hash,
  ),
);
const ram = {
  ...device,
  mac: "02:00:00:00:01:01",
  serial: "fixture",
  imageABI: "tstk-tvr1-rv32-v1",
  residentABI: 2,
  minimumReleaseCounter: 1,
  maximumCodeBytes: 0x11000,
  maximumDataBytes: 0x1000,
  maximumBssBytes: 0x3400,
  signedRAMSupported: true,
};
const result = await check(get, ram, "stable", true);
console.log(
  "ISPCS RAM catalog",
  result.available.map((r) => r.manifest.imageVersion),
  result.rejectedEntries,
);
if (result.recommended)
  console.log(
    "Verified RAM package bytes",
    (await pull(get, ram, "stable", true, result.recommended.packageSHA256))
      .length,
  );
