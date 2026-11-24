#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Execute actual sysfs/ioctl and driver functions with controlled scheduling."""
from pathlib import Path
import os
import re
import subprocess as sp
import sys
import tempfile

src = Path(sys.argv[1]).resolve()
mode = sys.argv[2] if len(sys.argv) > 2 else "fixed"
here = Path(__file__).resolve().parent

def read(name):
    p = src / name
    return p.read_text() if p.exists() else sp.check_output(
        ["git", "-C", str(src), "show", "HEAD:" + name], text=True)

def function(text, name):
    m = re.search(r"^(?:static [^\n]+\n)?(?:static [^\n]+ |(?:int|void|long) )?" +
                  name + r"\([^;{]+\{.*?\n\}", text, re.M | re.S)
    assert m, name
    return m.group()

with tempfile.TemporaryDirectory(prefix="ptp-v5-runtime-") as temp:
    out = Path(temp)
    if mode == "sja":
        text = read("drivers/net/dsa/sja1105/sja1105_ptp.c")
        functions = [function(text, n) for n in
                     ("sja1105_change_ptp_clk_pin_func", "sja1105_extts_enable")]
        fixture = "sja-runtime.c"
    else:
        ocp = read("drivers/ptp/ptp_ocp.c")
        sysfs = read("drivers/ptp/ptp_sysfs.c")
        core = read("drivers/ptp/ptp_chardev.c")
        functions = [function(ocp, n) for n in ("ptp_ocp_ts_enable", "ptp_ocp_enable")]
        functions += [function(sysfs, n) for n in
                      ("extts_enable_store", "pps_enable_store", "period_store")]
        functions += [function(core, "ptp_enable_pps")]
        fixture = "runtime.c"
    if "--mutation" in sys.argv:
        mutation = sys.argv[sys.argv.index("--mutation") + 1]
        names = {"extts-lock": "extts_enable_store", "pps-lock": "pps_enable_store",
                 "period-lock": "period_store", "sja-disable": "sja1105_extts_enable"}
        target = names[mutation]
        index = next(i for i, f in enumerate(functions) if target + "(" in f)
        if mutation == "sja-disable":
            assert functions[index].count("if (on) {") == 1
            functions[index] = functions[index].replace("if (on) {", "if (true) {", 1)
        else:
            old = "\tif (mutex_lock_interruptible(&ptp->pincfg_mux))\n\t\treturn -ERESTARTSYS;\n"
            assert old in functions[index]
            functions[index] = functions[index].replace(old, "", 1).replace(
                "\tmutex_unlock(&ptp->pincfg_mux);\n", "", 1)
    (out / "runtime.inc").write_text("\n".join(functions))
    binary = out / "test"
    sp.run([os.environ.get("CC", "cc"), "-std=gnu11", "-Wall", "-Wextra", "-Werror",
            "-Wno-unused-parameter", "-g", "-pthread", "-fsanitize=address,undefined",
            "-fno-sanitize-recover=all", "-I", str(out), str(here / fixture),
            "-o", str(binary)], check=True)
    sp.run([str(binary), mode], check=True, timeout=60)
    repeat = int(os.environ.get("REPEAT", "1"))
    for _ in range(1, repeat):
        sp.run([str(binary), mode], check=True, timeout=60, stdout=sp.DEVNULL)
    print("PASS:", repeat, "actual-function runtime runs", src, mode)
