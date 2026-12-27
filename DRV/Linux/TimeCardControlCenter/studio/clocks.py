# SPDX-License-Identifier: MIT
"""Clock comparisons. Only the Windows bridge can qualify a GNSS capture."""

import base64
import csv
import itertools
import json
import math
import os
import re
import select
import shlex
import subprocess
import time
from statistics import fmean

HEADER = [
    "start_utc",
    "elapsed_s",
    "clock",
    "phase_ns",
    "ppm",
    "residual_rms_ns",
    "correction_ppm",
    "interval_scale",
    "gnss_frames",
    "tp_frames",
    "ptm_pairs",
    "pps_supervisor",
    "restored",
]
NAMES = {"WiWi PHC", "Windows", "TGPIO counter", "X1 PHC", "PCIe root"}


def fit(points):
    if len(points) < 2 or any(not math.isfinite(v) for row in points for v in row):
        raise ValueError("At least two finite samples required.")
    if any(b[0] <= a[0] for a, b in itertools.pairwise(points)):
        raise ValueError("Elapsed times must increase.")
    tx, ty = map(fmean, zip(*points))
    slope = sum((x - tx) * (y - ty) for x, y in points) / sum(
        (x - tx) ** 2 for x, y in points
    )
    rms = math.sqrt(fmean((y - ty - slope * (x - tx)) ** 2 for x, y in points))
    if not math.isfinite(slope + rms):
        raise ValueError("Invalid clock fit.")
    return slope / 1000, rms


def load(path):
    with open(path, encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        if reader.fieldnames != HEADER:
            raise ValueError("Choose a Studio calibration phase CSV.")
        groups = {}
        epoch = None
        for i, row in enumerate(reader):
            if (
                i >= 1600
                or row["clock"] not in NAMES
                or None in row.values()
                or None in row
            ):
                raise ValueError("Invalid calibration series.")
            epoch = epoch or row["start_utc"]
            group = groups.setdefault(row["clock"], [])
            if row["start_utc"] != epoch or float(row["elapsed_s"]) != len(group):
                raise ValueError("Mixed sessions or missing samples.")
            group.append((float(row["elapsed_s"]), float(row["phase_ns"])))
    if not groups:
        raise ValueError("Empty phase file.")
    for series in groups.values():
        fit(series)
    return groups


def local_sample(fd):
    # TIME_CLOCKFD is the Linux dynamic clock ID for an open PHC.
    clockid = ((~fd) << 3) | 3

    def read():
        start = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
        value = time.clock_gettime_ns(clockid)
        end = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
        return end - start, (start + end) // 2, value

    width, mid, value = min(read() for _ in range(7))
    if not 0 <= width < 1_000_000:
        raise ValueError("Clock read took over 1 ms.")
    return mid, value - mid


def validate(report, duration, ptm):
    if report["Seconds"] != duration or not 0 <= report["Elapsed"] <= duration + 10:
        raise ValueError("Capture duration mismatch.")
    names = {t["Clock"] for t in report["Traces"]}
    count = report["Edges"]
    if (
        len(names) != len(report["Traces"])
        or not {"WiWi PHC", "Windows"} <= names <= NAMES
        or ("X1 PHC" in names) != ptm
        or ("PCIe root" in names) != ptm
        or (ptm and report["PtmPairs"] < 2)
        or not 0 <= count <= duration + 2
        or (report["Finished"] and (not report["Restored"] or count < duration - 2))
    ):
        raise ValueError(
            "Incomplete or inconsistent calibration report. Verify channel restoration."
        )
    for t in report["Traces"]:
        if len(t["PhaseNs"]) != count or not all(
            math.isfinite(v) for v in t["PhaseNs"]
        ):
            raise ValueError("Invalid phase data.")
        if count >= 2:
            ppm, rms = fit(list(enumerate(t["PhaseNs"])))
            if t.get("CorrectionPpm") is not None and not (
                report["Finished"]
                and report["Restored"]
                and report["Fixes"] >= 2
                and report["Pulses"] >= 2
                and count >= 31
                and abs(ppm) < 1000
                and rms < 5000
                and abs(t["Scale"] - 1 / (1 + ppm / 1e6)) < 1e-10
                and abs(t["CorrectionPpm"] - (t["Scale"] - 1) * 1e6) < 1e-5
            ):
                raise ValueError("Unqualified interval correction.")
    return {t["Clock"]: list(enumerate(t["PhaseNs"])) for t in report["Traces"]}


def save(stream, report):
    writer = csv.writer(stream)
    writer.writerow(HEADER)
    for trace in report["Traces"]:
        for i, value in enumerate(trace["PhaseNs"]):
            writer.writerow(
                [
                    re.sub("[^0-9T:.Z-]", "", report["StartedUtc"]),
                    i,
                    trace["Clock"],
                    value,
                    trace["Ppm"],
                    trace["ResidualNs"],
                    trace.get("CorrectionPpm"),
                    trace.get("Scale"),
                    report["Fixes"],
                    report["Pulses"],
                    report["PtmPairs"],
                    report["Supervisor"],
                    report["Restored"],
                ]
            )


class Bridge:
    def __init__(self, host, path):
        if not re.fullmatch(
            r"[a-zA-Z0-9_][a-zA-Z0-9_@.:-]{0,180}", host
        ) or not re.fullmatch(r"[^\x00-\x1f]{1,2048}", path):
            raise ValueError(
                "Use a trusted SSH host and absolute bridge executable path."
            )
        if path.startswith("/"):
            command = shlex.quote(path) + " --control"
        elif re.fullmatch(r"[A-Za-z]:[/\\].+\.exe", path, re.IGNORECASE):
            script = "& '" + path.replace("'", "''") + "' --control"
            command = (
                "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand "
                + base64.b64encode(script.encode("utf-16le")).decode()
            )
        else:
            raise ValueError("Use an absolute bridge path.")
        self.child = subprocess.Popen(
            [
                os.getenv("STUDIO_SSH", "/usr/bin/ssh"),
                "-T",
                "-oBatchMode=yes",
                "-oStrictHostKeyChecking=yes",
                "-oConnectTimeout=8",
                "-oServerAliveInterval=5",
                "-oServerAliveCountMax=2",
                "-oForwardAgent=no",
                "-oClearAllForwardings=yes",
                "--",
                host,
                command,
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
        )

    def call(self, op, **args):
        self.child.stdin.write(json.dumps(dict(op=op, **args)).encode() + b"\n")
        self.child.stdin.flush()
        deadline = time.monotonic() + (900 if op == "flash" else 20)
        data = bytearray()
        while len(data) <= 2097152:
            if not select.select(
                [self.child.stdout], [], [], max(0, deadline - time.monotonic())
            )[0]:
                raise TimeoutError(
                    "Bridge timed out. Verify the channel state on the host."
                )
            chunk = os.read(self.child.stdout.fileno(), 65536)
            if not chunk:
                raise OSError(
                    "Bridge disconnected. Check SSH, bridge path and channel state."
                )
            data.extend(chunk)
            if data.endswith(b"\n"):
                break
        if len(data) > 2097152:
            raise ValueError("Oversized bridge reply.")
        frame = json.loads(data)
        if frame.get("protocol") != 1 or frame.get("ok") is not True:
            raise ValueError(frame.get("error") or "Invalid bridge response.")
        return frame["data"]

    def review(self, reference, target, duration):
        if not reference or target == reference or duration not in (60, 120, 300):
            raise ValueError("Select distinct reference and target devices.")
        snap = self.call("snapshot", service=reference)
        if snap.get("service") != reference or "gnss-calibration-v1" not in snap.get(
            "features", []
        ):
            raise ValueError(
                "The selected Windows bridge needs the GNSS calibration update."
            )
        review = self.call(
            "prepare",
            service=reference,
            action="gnss-calibration",
            args=[target, str(duration), "keep"],
        )["review"]
        if review.get("service") != reference or not review.get("token"):
            raise ValueError("Invalid capture review.")
        return review

    def close(self):
        self.child.stdin.close()
        try:
            self.child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.child.terminate()
            self.child.wait(timeout=5)
        self.child.stdout.close()
