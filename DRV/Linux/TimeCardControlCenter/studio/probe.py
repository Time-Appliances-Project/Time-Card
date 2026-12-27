# SPDX-License-Identifier: MIT
"""Read-only PHC sampler for unattended Linux hosts."""

import argparse
import contextlib
import json
import re
import time
from pathlib import Path

from clocks import fit, local_sample
from cross import extended_cross_timestamp
from linux_bridge import precise_pair


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=3)
    options = parser.parse_args()
    if not 1 <= options.seconds <= 3600:
        parser.error("Choose a duration from 1 to 3600 seconds")
    with contextlib.ExitStack() as files:
        active = {}
        for path in sorted(Path("/dev").glob("ptp[0-9]*")):
            if not path.is_char_device() or not re.fullmatch(r"ptp\d+", path.name):
                continue
            try:
                fd = files.enter_context(path.open("rb", buffering=0)).fileno()
                mid, value = local_sample(fd)
                active[path] = (fd, mid, value, [(0, 0)])
                info = {"device": str(path), "precise": precise_pair(fd)}
                try:
                    info["extended"] = extended_cross_timestamp(fd, 0)._asdict()
                except (OSError, ValueError) as exc:
                    info["extended"] = {"error": str(exc)}
                print(json.dumps(info), flush=True)
            except OSError as error:
                print(
                    json.dumps({"device": str(path), "error": str(error)}), flush=True
                )
        if not active:
            raise SystemExit(
                "No readable PHC. Check /dev/ptp permissions and the Snap ptp connection."
            )
        for _ in range(options.seconds):
            time.sleep(1)
            for path, (fd, t0, v0, points) in active.items():
                t, v = local_sample(fd)
                points.append(((t - t0) / 1e9, v - v0))
                ppm, rms = fit(points)
                print(
                    json.dumps(
                        {
                            "device": str(path),
                            "elapsed_s": points[-1][0],
                            "phase_ns": v - v0,
                            "reference": "MONOTONIC_RAW",
                            "ppm": ppm,
                            "residual_ns": rms,
                        }
                    ),
                    flush=True,
                )


if __name__ == "__main__":
    main()
