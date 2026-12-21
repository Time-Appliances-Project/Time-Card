// Bundled privately with the same package validators used by ISPCS.
import {
  discoverFirmwareUpdates,
  validateFirmwareDownload,
} from "./packages/timestick-firmware/catalog";
import {
  discoverRAMReleases,
  validateRAMDownload,
} from "./packages/timestick-firmware/ram-catalog";
import { ramFirmwareTrust } from "./packages/timestick-firmware/ram-package";
import {
  RAM_RELEASE_KEY_ID,
  RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64,
} from "./packages/timestick-firmware/ram-release-authority";

const origin = "https://api.ispcs.app";
async function trustFor(ram) {
  const spki = ram ? RAM_RELEASE_PUBLIC_KEY_SPKI_BASE64 : "PUBLIC_DER";
  const bytes = Uint8Array.from(atob(spki), (x) => x.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "spki",
    bytes,
    { name: "RSA-PSS", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const sha256 = async (data) =>
    new Uint8Array(await crypto.subtle.digest("SHA-256", data));
  const keys = new Map([
    [
      ram ? RAM_RELEASE_KEY_ID : "timestick-persistent-2026-01",
      {
        algorithm: "rsa-pss-sha256-3072",
        signatureBytes: 384,
        verify: (msg, sig) =>
          crypto.subtle.verify(
            { name: "RSA-PSS", saltLength: 32 },
            key,
            sig,
            msg,
          ),
      },
    ],
  ]);
  return ram ? ramFirmwareTrust(sha256, keys) : { keys, sha256 };
}
export async function check(
  fetchBytes,
  device,
  channel = "stable",
  ram = false,
) {
  const trust = await trustFor(ram);
  const { model, chip, hardwareRevision, imageABI } = device;
  if (model !== "TimeStick3" || chip !== "AX88279A")
    throw Error("Time Stick V3 device identity required");
  const query = {
    model,
    chip,
    hardwareRevision,
    imageABI,
    channel,
    purpose: ram ? "volatile-ram" : "persistent",
    after: ram
      ? Math.max(0, device.minimumReleaseCounter - 1)
      : device.releaseCounter,
  };
  const catalog = JSON.parse(
    new TextDecoder("utf-8", { fatal: true }).decode(await fetchBytes(query)),
  );
  const scan = ram ? discoverRAMReleases : discoverFirmwareUpdates;
  const found = await scan(catalog, device, trust, {
    channel,
    appVersion: "1.56.3",
    allowedDownloadOrigins: new Set([origin]),
  });
  if (found.rejectedEntries && !found.recommended)
    throw Error("Unverified release metadata. No package selected.");
  return found;
}
export async function pull(fetchBytes, device, channel, ram, digest) {
  const { recommended } = await check(fetchBytes, device, channel, ram);
  if (!recommended || recommended.packageSHA256 !== digest)
    throw Error("Release changed or incompatible. Refresh first.");
  const bytes = await fetchBytes({ digest });
  const verify = ram ? validateRAMDownload : validateFirmwareDownload;
  await verify(bytes, recommended, await trustFor(ram));
  return bytes;
}
