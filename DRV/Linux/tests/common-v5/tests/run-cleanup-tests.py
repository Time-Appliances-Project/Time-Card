#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Execute source-derived PTP cleanup and OCP callbacks in an instrumented model.

No kernel module, hardware access, installation, or network action.
"""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

source = Path(sys.argv[1]).resolve()
here = Path(__file__).resolve().parent
out = Path(tempfile.mkdtemp(prefix="ptp-cleanup-"))


def read(path):
    p = source / path
    if p.exists():
        return p.read_text()
    return subprocess.check_output(["git", "-C", str(source), "show", f"HEAD:{path}"], text=True)


def function(text, name):
    match = re.search(r"^(?:static [^\n]+\n)?(?:static [^\n]+ |(?:int|void|long) )?" +
                      name + r"\([^;{]+\{.*?\n\}", text, re.M | re.S)
    assert match, name
    return match.group()


ocp = read("drivers/ptp/ptp_ocp.c")
core = read("drivers/ptp/ptp_chardev.c")
clock = read("drivers/ptp/ptp_clock.c")
posix = read("kernel/time/posix-clock.c")
assert "ts_stopping" not in ocp, "New tests target core cleanup, not the old guard"
assert ".n_ext_ts\t= 6" in ocp and "bp->ptp_info.n_pins = 4" in ocp
detach = function(ocp, "ptp_ocp_detach")
pre_disable = "/* Disable interrupts" in detach
prefix = detach[detach.index("\t/* Disable interrupts"):detach.index("\tif (bp->ptp)")] if pre_disable else "\t(void)bp;\n"
ready = function(ocp, "ptp_ocp_timing_ready") if "static bool ptp_ocp_timing_ready(" in ocp else ""
functions = [ready, function(ocp, "ptp_ocp_ts_enable"), function(ocp, "ptp_ocp_enable"),
             function(core, "ptp_disable_pinfunc"), function(core, "ptp_disable_all_events"),
             function(posix, "posix_clock_unregister"), function(clock, "ptp_clock_unregister"),
             "static void detach_disable(struct ptp_ocp *bp)\n{\n" + prefix + "}\n"]
fixture = ("#define PRE_DISABLE 1\n" if pre_disable else "") + ("#define HAVE_WIWI_READY 1\n" if ready else "") + "\n".join(functions)
old = "info->n_ext_ts" not in function(core, "ptp_disable_all_events")
mode = "old" if old else "fixed"

if "--mutation" in sys.argv:
    mutation = sys.argv[sys.argv.index("--mutation") + 1]
    changes = {
        "skip-last-channel": ("i < info->n_ext_ts", "i + 1 < info->n_ext_ts"),
        "skip-pps": ("if (info->pps)", "if (false && info->pps)"),
        "cleanup-before-interface": ("posix_clock_unregister(&ptp->clock);\n\n\t/* Disable all sources of event generation. */\n\tptp_disable_all_events(ptp);", "ptp_disable_all_events(ptp);\n\tposix_clock_unregister(&ptp->clock);"),
        "missing-irq-drain": ("synchronize_irq(irq_vec);", "(void)irq_vec;"),
        "missing-readback": ("ioread32(&reg->intr_mask);", "(void)reg->intr_mask;"),
        "pps-drop-other-user": ("bp->pps_req_map &= ~req;", "bp->pps_req_map = 0;"),
        "skip-empty-map-drain": ("if (old_map && bp->pps_req_map)",
                                 "if ((!!old_map ^ !!bp->pps_req_map) == 0)"),
        "block-closed-gate-disable": ("if (enable && !ptp_ocp_timing_ready(bp))",
                                      "if (!ptp_ocp_timing_ready(bp))"),
    }
    a, b = changes[mutation]
    assert fixture.count(a) == 1, (mutation, fixture.count(a))
    fixture = fixture.replace(a, b)

(out / "cleanup.inc").write_text(fixture)
binary = out / "cleanup"
cmd = [os.environ.get("CC", "cc"), "-std=gnu11", "-Wall", "-Wextra", "-Werror",
       "-Wno-unused-function", "-g", "-pthread", "-fsanitize=address,undefined",
       "-fno-sanitize-recover=all", "-I", str(out), str(here / "cleanup_test.c"), "-o", str(binary)]
subprocess.run(cmd, check=True)
subprocess.run([str(binary), mode], check=True, timeout=30)
repeat = int(os.environ.get("REPEAT", "1"))
for _ in range(1, repeat):
    subprocess.run([str(binary), mode], check=True, timeout=30, stdout=subprocess.DEVNULL)
print(f"PASS: {repeat} {mode} cleanup/shared-PPS runs; source: {source}")
print(f"Fixtures and binary: {out}")
