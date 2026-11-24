#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Check the incremental X1 claim and the independent rebind-only patch."""
from pathlib import Path
import os
import subprocess as sp
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
src = Path(sys.argv[1]).resolve()
runner = root / "tests/run-routing-tests.py"

def git(*args, env=None):
    return sp.check_output(["git", "-C", str(src), *args], env=env)

def snapshot(temp, rev):
    for name in ("drivers/ptp/ptp_ocp.c", "drivers/dpll/dpll_netlink.c"):
        p = Path(temp) / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(git("show", rev + ":" + name))

with tempfile.TemporaryDirectory(prefix="ptp-v5-boundary-") as temp:
    # After patch 4, before either disabled-input patch.
    snapshot(temp, "HEAD~4")
    sp.run([sys.executable, str(runner), temp, "x1-disabled"], check=True)
    sp.run([sys.executable, str(runner), temp, "x1-direction"], check=True)
    print("PASS: X1 zero-selector recovery already works before patches 5 and 6", flush=True)

with tempfile.TemporaryDirectory(prefix="ptp-v5-independent-") as temp:
    snapshot(temp, "HEAD~8")
    old = sp.run([sys.executable, str(runner), temp, "rebind-only"],
                 capture_output=True, text=True)
    assert old.returncode and "Assertion" in old.stderr and "error:" not in old.stderr
    print("PASS: unmodified net base reproduces lost rebind state at runtime", flush=True)
    env = dict(os.environ, GIT_INDEX_FILE=str(Path(temp) / "index"))
    git("read-tree", "HEAD~8", env=env)
    patch = next((root / "mail").glob("0005-*.patch"))
    git("apply", "--cached", "--check", str(patch), env=env)
    git("apply", "--cached", str(patch), env=env)
    (Path(temp) / "drivers/ptp/ptp_ocp.c").write_bytes(git("show", ":drivers/ptp/ptp_ocp.c", env=env))
    sp.run([sys.executable, str(runner), temp, "rebind-only"], check=True)
    print("PASS: patch 5 applies and fixes rebind without any other v5 patch or DPLL test calls")
