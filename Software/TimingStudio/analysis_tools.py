"""Replay-only PTPBox analytics. All inputs are normalized by the workspace."""

import json
import urllib.request
from pathlib import Path

from engine import bounded, require


def analyze(body):
    if not (Path(__file__).parent / "vendor/research.py").exists():
        raise ValueError("Prepare the PTPBox research module first")
    from vendor import research as r

    groups = body["channels"]
    require(
        isinstance(groups, list) and 1 <= len(groups) <= 8,
        "Choose up to eight channels",
    )
    ids = ["ch" + str(i + 1) for i in range(len(groups))]
    dt = bounded(body["period"], 1e-6, 3600, "sample interval")
    n = len(groups[0])
    require(
        32 <= n <= 1024 and all(isinstance(g, list) and len(g) == n for g in groups),
        "Choose 32 to 1,024 aligned samples",
    )
    for g in groups:
        for v in g:
            bounded(v, -1e15, 1e15, "signal")
    phase = groups[0]
    kind = body["method"]
    if kind == "Stability":
        metrics = r.stability_metrics(phase, dt)
        return dict(
            summary=r.clock_stability_summary(phase, dt, metrics), metrics=metrics
        )
    if kind == "Change points":
        return r.bayesian_change_points(phase)
    if kind == "Fractal analysis":
        return r.fractal_analysis(phase)
    if kind == "Entropy":
        return r.multiscale_sample_entropy(phase)
    if kind == "PI optimization":
        return r.safe_bayesian_tune(
            phase,
            dt,
            bounded(body["kp"], 0.001, 1, "Kp"),
            bounded(body["ki"], 0.00001, 0.5, "Ki"),
        )
    require(len(groups) >= 2, "Select at least one overlay.")
    if kind == "Ensemble clock":
        return r.ensemble_clock(ids, groups)
    if kind == "Dynamic modes":
        return r.koopman_dmd(groups)
    if kind == "Spectral cascade":
        return r.spectral_cascade_analysis(ids, groups, dt)
    if kind == "ARX response":
        return r.identify_arx(phase, groups[1], dt)
    if kind == "Stability atlas":
        return r.dynamic_stability_atlas(phase, groups[1], dt)
    raise ValueError("Unknown analysis")


def box_capture(agent, since, handler):
    # Address supplied only on the command line. No arbitrary browser destinations.
    t = bounded(since, 0, 1e11, "cursor")
    request = urllib.request.Request(
        agent.rstrip("/") + "/api/phc?history=60&since=" + str(t)
    )
    with urllib.request.build_opener(handler()).open(request, timeout=5) as res:
        data = res.read(4000001)
    require(len(data) <= 4000000, "Capture too large")
    return json.loads(data)["clocks"]
