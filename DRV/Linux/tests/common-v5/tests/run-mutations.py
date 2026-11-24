#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Require deliberate regressions to fail assertions, not just fail to compile."""
from pathlib import Path
import subprocess
import sys

runner = Path(__file__).with_name("run-cleanup-tests.py")
has_wiwi = "ptp_ocp_timing_ready" in (Path(sys.argv[1]) / "drivers/ptp/ptp_ocp.c").read_text()
for name in ("skip-last-channel", "skip-pps", "cleanup-before-interface",
             "missing-irq-drain", "missing-readback", "pps-drop-other-user",
             "skip-empty-map-drain", "block-closed-gate-disable"):
    if name == "block-closed-gate-disable" and not has_wiwi:
        continue
    run = subprocess.run([sys.executable, str(runner), sys.argv[1], "--mutation", name],
                         text=True, capture_output=True, timeout=40)
    assert run.returncode != 0 and "Assertion" in run.stderr, (name, run.stdout, run.stderr)
    print("PASS: rejected", name, "with a runtime assertion")
