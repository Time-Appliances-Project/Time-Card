#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Require runtime assertion failures for each new v5 correction."""
from pathlib import Path
import subprocess as sp
import sys

runner = Path(__file__).with_name("run-runtime-tests.py")
for name in ("extts-lock", "pps-lock", "period-lock", "sja-disable"):
    mode = "sja" if name == "sja-disable" else "fixed"
    r = sp.run([sys.executable, str(runner), sys.argv[1], mode, "--mutation", name],
               text=True, capture_output=True, timeout=60)
    assert r.returncode and "Assertion" in r.stderr and "error:" not in r.stderr, (
        name, r.stdout, r.stderr)
    print("PASS: rejected", name, "with a runtime assertion")
