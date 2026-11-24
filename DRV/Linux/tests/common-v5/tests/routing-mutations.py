#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Prove the common SMA/DPLL regression assertions detect the old bugs."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = Path(sys.argv[1]).resolve()
path = Path("drivers/ptp/ptp_ocp.c")
text = (source / path).read_text()
runner = Path(__file__).with_name("run-routing-tests.py")
cases = {
    "table-index-instead-of-selector": (
        "return ptp_ocp_sma_store_val(bp, tbl[i].value,",
        "return ptp_ocp_sma_store_val(bp, i,"),
    "unmasked-direction-bit": (
        "val = bp->sma_op->get(bp, sma_nr + 1);\n\tval &= SMA_SELECT_MASK;",
        "val = bp->sma_op->get(bp, sma_nr + 1);"),
    "disabled-input-reports-ten-mhz": (
        "if (sma->mode == SMA_MODE_IN && sma->disabled)\n\t\tval = SMA_DISABLE;",
        "if (false)\n\t\tval = SMA_DISABLE;"),
    "incorrect-dcf-frequency": (
        '{ .name = "DCF",\t.value = 0x0020,  .frequency = 77500 },',
        '{ .name = "DCF",\t.value = 0x0020,  .frequency = 77000 },'),
    "reject-combined-inputs": (
        "if (sma->mode == SMA_MODE_OUT)\n\t\treturn -EINVAL;",
        "if (true)\n\t\treturn -EINVAL;"),
    "guess-conflicting-frequency": (
        "if (*frequency && *frequency != tbl[i].frequency)",
        "if (false && *frequency && *frequency != tbl[i].frequency)"),
    "forget-disabled-on-rebind": (
        "bp->sma[i].disabled = !(reg & SMA_ENABLE);",
        "bp->sma[i].disabled = false;"),
    "misclassify-disconnected-direction": (
        "if (bp->sma[i].disabled)\n\t\t\t\tbp->sma[i].mode = SMA_MODE_IN;",
        "if (false && bp->sma[i].disabled)\n\t\t\t\tbp->sma[i].mode = SMA_MODE_IN;"),
    "art-one-mhz": (
        '{ .name = "10Mhz",\t.value = 0x0008,  .frequency = 10000000 },',
        '{ .name = "10Mhz",\t.value = 0x0008,  .frequency = 1000000 },'),
}
extra = {"reject-combined-inputs": "multi", "guess-conflicting-frequency": "multi",
         "forget-disabled-on-rebind": "rebind", "misclassify-disconnected-direction": "rebind",
         "art-one-mhz": "art"}
core = subprocess.check_output(["git", "-C", str(source), "show",
                                "HEAD:drivers/dpll/dpll_netlink.c"], text=True)
for name, (old, new) in cases.items():
    assert old in text, name
    with tempfile.TemporaryDirectory(prefix="wiwi-route-mutant-") as temp:
        mutant = Path(temp) / path
        mutant.parent.mkdir(parents=True)
        mutant.write_text(text.replace(old, new, 1))
        core_path = Path(temp) / "drivers/dpll/dpll_netlink.c"
        core_path.parent.mkdir(parents=True)
        core_path.write_text(core)
        args = [extra[name]] if name in extra else []
        run = subprocess.run([sys.executable, str(runner), temp, *args], text=True,
                             capture_output=True, timeout=40)
        assert run.returncode != 0 and "Assertion" in run.stderr, (
            name, run.stdout, run.stderr)
        print("PASS: rejected", name, "with a runtime assertion")
