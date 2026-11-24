#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Compile actual driver functions against instrumented userspace stubs.

Generated .inc files live in a new temporary directory. No hardware is used.
"""
import os
import pathlib
import re
import subprocess
import sys
import tempfile

source = pathlib.Path(sys.argv[1])
text = (source / "drivers/ptp/ptp_ocp.c").read_text()
here = pathlib.Path(__file__).resolve().parent
out = pathlib.Path(tempfile.mkdtemp(prefix="timecard-regression-"))
print(f"Generated fixtures: {out}", flush=True)


def function(name):
    m = re.search(r"^(?:static [^\n]+\n)?(?:static [^\n]+ )?" + name + r"\([^;{]+\{.*?\n\}", text, re.M | re.S)
    assert m, name
    return m.group()


def run(name, extra=(), args=()):
    binary = out / name
    subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-Wall", "-Wextra",
                    "-Werror", "-g", "-pthread", "-fno-strict-overflow",
                    "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                    "-I", str(out), *extra, str(here / (name + "_test.c")),
                    "-o", str(binary)], check=True)
    subprocess.run([str(binary), *args], check=True, timeout=30)
    repeat = int(os.environ.get("REPEAT", "1")) if name == "removal" else 1
    for _ in range(1, repeat):
        subprocess.run([str(binary), *args], check=True, timeout=30,
                       stdout=subprocess.DEVNULL)
    if repeat > 1:
        print(f"PASS: {repeat} consecutive removal harness runs", flush=True)


tables = []
names = ["ptp_ocp_sma_in", "ptp_ocp_sma_out", "ptp_ocp_art_sma_in", "ptp_ocp_art_sma_out"]
names += ["ptp_ocp_adva_sma_in", "ptp_ocp_adva_sma_out",
          "ptp_ocp_adva_x1_sma_in", "ptp_ocp_adva_x1_sma_out"]
wiwi = "ptp_ocp_sma_wiwi_init(" in text
if wiwi:
    names += ["ptp_ocp_wiwi_sma_out"]
for name in names:
    tables.append(re.search(r"static const struct ocp_selector " + name + r"\[\] = \{.*?\n\};", text, re.S).group())
defines = "\n".join(re.findall(r"^#define SMA_(?:ENABLE|DISABLE|SELECT_MASK).*", text, re.M))
funcs = ["ptp_ocp_sma_fb_get", "ptp_ocp_sma_fb_set_output", "ptp_ocp_sma_fb_set_inputs",
         "ptp_ocp_sma_fb_init", "ptp_ocp_sma_set_inputs", "ptp_ocp_sma_set_output",
         "ptp_ocp_sma_store_val", "ptp_ocp_dpll_frequency_set",
         "ptp_ocp_dpll_frequency_get", "ptp_ocp_dpll_direction_set"]
funcs += ["ptp_ocp_art_sma_init", "ptp_ocp_art_sma_get", "ptp_ocp_art_sma_set"]
if wiwi:
    funcs += ["ptp_ocp_sma_wiwi_init", "ptp_ocp_sma_get", "ptp_ocp_show_output",
              "ptp_ocp_show_inputs", "ptp_ocp_sma_show"]
(out / "sma.inc").write_text(defines + "\n" + "\n".join(tables + [function(n) for n in funcs]))
core_path = source / "drivers/dpll/dpll_netlink.c"
netlink = core_path.read_text() if core_path.exists() else subprocess.check_output(
    ["git", "-C", str(source), "show", "HEAD:drivers/dpll/dpll_netlink.c"], text=True)
core = []
for name in ("dpll_pin_is_freq_supported", "dpll_pin_freq_set"):
    core.append(re.search(r"^(?:static [^\n]+\n)?(?:static [^\n]+ )?" + name +
                         r"\([^;{]+\{.*?\n\}", netlink, re.M | re.S).group())
(out / "core.inc").write_text("\n".join(core))
run("sma", extra=("-DHAVE_WIWI_INIT",) if wiwi else (), args=tuple(sys.argv[2:]))
