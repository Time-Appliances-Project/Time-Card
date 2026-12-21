"""Build private integrations from existing PTPBox and ISPCS checkouts."""

import argparse
import ast
import base64
import hashlib
import shutil
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent
vendor = root / "vendor"
vendor.mkdir(exist_ok=True)
parser = argparse.ArgumentParser()
parser.add_argument("--ptpbox", type=Path)
parser.add_argument("--ispcs", type=Path)
args = parser.parse_args()


def extract_clock_reader(source):
    # Copy only the PHC read helpers. No web server or controller on the timing host.
    names = set(
        "PtpClockTime PtpSysOffsetPrecise PtpSysOffsetExtended PhcCrossTimestamp linux_iowr ptp_time_ns precise_cross_timestamp extended_cross_timestamp PTP_SYS_OFFSET_PRECISE PTP_SYS_OFFSET_EXTENDED CLOCK_MONOTONIC_RAW PHC_CROSS_TIMESTAMP_SAMPLES".split()
    )
    pieces = ["import ctypes, errno, fcntl", "from dataclasses import dataclass"]
    for item in ast.parse(source).body:
        name = getattr(item, "name", None)
        if isinstance(item, ast.Assign) and isinstance(item.targets[0], ast.Name):
            name = item.targets[0].id
        if name in names:
            names.remove(name)
            pieces.append(ast.unparse(item))
    if names:
        raise ValueError("Unsupported PTPBox clock reader")
    return "\n\n".join(pieces) + "\n"


if args.ptpbox:
    p = args.ptpbox.resolve()
    dest = vendor / "ptpbox"
    # Build a local console from a private copy, without changing the upstream tree.
    with tempfile.TemporaryDirectory() as work:
        stage = Path(work)
        for directory in ["app", "standalone", "public"]:
            shutil.copytree(p / directory, stage / directory)
        for name in ["package.json", "vite.standalone.config.ts", "postcss.config.mjs"]:
            shutil.copyfile(p / name, stage / name)
        (stage / "node_modules").symlink_to(
            p / "node_modules", target_is_directory=True
        )
        page = stage / "app/page.tsx"
        text = page.read_text()
        updates = {
            "Cascade A · 7 hops": "{nodes.length} clock channels",
            "Seven-stage clock cascade": "Hardware clocks",
            "Compare every NIC PHC against BC1 while LinuxPTP synchronizes the isolated daisy chain.": "Compare hardware clock timestamps against the first PHC in the current map.",
            "http://192.168.1.60:8090": "http://127.0.0.1:8090",
            "<code>192.168.1.60</code>": '<code>{agentStatus?.hostname ?? "Awaiting host"}</code>',
            'connection === "live" || agentStatus?.running ? "RUNNING"': 'agentStatus?.running ? "RUNNING"',
            'agentStatus?.linuxptp ?? "4.4"': 'agentStatus?.linuxptp ?? "?"',
            "agentStatus?.ptp_interfaces ?? 16": 'agentStatus?.ptp_interfaces ?? "?"',
            "label: `${clock.id}": 'label: new URLSearchParams(location.search).has("observer") ? clock.id : `${clock.id}',
            'node.role === "Boundary" ? "BC"': 'new URLSearchParams(location.search).has("observer") ? "PHC" : node.role === "Boundary" ? "BC"',
        }
        for old, new in updates.items():
            text = text.replace(old, new)
        page.write_text(text)
        subprocess.run(["npm", "run", "build:standalone"], cwd=stage, check=True)
        shutil.copytree(stage / "dist-standalone", dest, dirs_exist_ok=True)
    observer = vendor / "observer"
    observer.mkdir(exist_ok=True)
    for component in [
        "agent",
        "access",
        "phc_store",
        "system",
        "thermal",
        "holdover_control",
    ]:
        filename = "ptpbox_" + component + ".py"
        shutil.copyfile(p / "agent" / filename, observer / filename)
    shutil.copyfile(p / "LICENSE", vendor / "PTPBox-LICENSE")
    shutil.copyfile(p / "agent/ptpbox_research.py", vendor / "research.py")
    (vendor / "cross.py").write_text(
        extract_clock_reader((p / "agent/ptpbox_agent.py").read_text())
    )
    for asset in (dest / "assets").glob("*.js"):
        asset.write_text(asset.read_text().replace(chr(8212), "-"))
    # Local package starts with an explicit agent URL, never a default LAN address.
    page = dest / "standalone/index.html"
    page.write_text(page.read_text().replace(chr(8212), "|"))
if args.ispcs:
    repo = args.ispcs.resolve()
    app = repo / "apps/timestick"
    dest = vendor / "stick"
    shutil.copytree(
        app / "dist/web",
        dest,
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns("*.mjs"),
    )
    # Load the SDK bootstrap as an external module under Studio's self-only CSP.
    page = dest / "index.html"
    before, block = page.read_text().split('<script type="module">', 1)
    bootstrap, after = block.split("</script>", 1)
    (dest / "bootstrap.js").write_text("import '/native-io.mjs';\n"+bootstrap)
    page.write_text(
        before + '<script type="module" src="./bootstrap.js"></script>' + after
    )
    pk = (
        repo
        / "apps/mobile/modules/timestick-native/ios/FactoryFirmware/persistent-public.der"
    )
    key = pk.read_bytes()
    if (
        hashlib.sha256(key).hexdigest()
        != "d78d4d386280e26081c21780bf06f796cd2e82c56a0024d6bfe006646dcd4aa5"
    ):
        raise ValueError("Unexpected ISPCS public key")
    verifier = (
        (root / "firmware.js")
        .read_text()
        .replace("PUBLIC_DER", base64.b64encode(key).decode())
    )
    subprocess.run(
        [
            str(app / "node_modules/.bin/esbuild"),
            "--bundle",
            "--format=esm",
            "--platform=browser",
            "--outfile=" + str(vendor / "firmware.mjs"),
        ],
        cwd=repo,
        check=True,
        text=True,
        input=verifier,
    )
