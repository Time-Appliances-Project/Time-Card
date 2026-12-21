"""Deterministic closed-loop oscillator simulation with the live servo implementations."""

import math
import random
from pathlib import Path

import engine
from engine import MODES, Servo, bounded, require

research = Path(__file__).resolve().parent / "vendor/research.py"
if research.exists():
    from vendor.research import AdaptiveKalman3, InteractingMultipleModel

    engine.AdaptiveKalman3 = AdaptiveKalman3
    engine.InteractingMultipleModel = InteractingMultipleModel


def compare(p):
    def num(k, d, lo, hi, whole=False):
        return bounded(p.get(k, d), lo, hi, k, whole)

    options = {
        k: num(k, *v)
        for k, v in dict(
            kp=(0.35, 0.001, 1),
            ki=(0.025, 0.00001, 0.5),
            window=(24, 3, 512, True),
            noise=(50, 0.01, 1e6),
            process=(2, 0.001, 1e5),
            limit=(50000, 1, 500000),
            lock=(250, 0.01, 1e9),
            hz=(2, 0.125, 32),
        ).items()
    }
    options["guard"] = 1e15
    modes = p.get("modes", ["PI", "LinReg", "Kalman"])
    require(
        isinstance(modes, list)
        and 1 <= len(modes) <= 8
        and all(m in MODES for m in modes),
        "Select servos",
    )
    count = num("count", 600, 10, 3600, True)
    rng = random.Random(num("seed", 42, 0, 1000000, True))
    dt = 1 / options["hz"]
    wander = [
        rng.gauss(0, num("wander", 0.3, 0, 1000) * math.sqrt(dt)) for _ in range(count)
    ]
    noise = [rng.gauss(0, options["noise"]) for _ in range(count)]
    steps = num("jump", 3000, -1e8, 1e8)
    begin = num("holdAt", 60, 0, 100)
    end = min(100, begin + num("holdFor", 18, 0, 100))
    result = {}
    for mode in modes:
        if mode in ["Adaptive Kalman", "IMM"] and not research.exists():
            raise ValueError("Attach PTPBox research to run this filter")
        controller = Servo(dict(options, servo=mode))
        x = num("initial", 5000, -1e8, 1e8)
        y = num("skew", 400, -1e6, 1e6)
        drift = num("drift", 0.05, -1000, 1000)
        rows = []
        for i in range(count):
            if i == count // 3:
                x += steps
            hold = begin <= 100 * i / count < end
            observation = x + noise[i]
            diag = (
                controller.step(observation, i * dt, hold)
                if mode != "Monitor"
                else dict(freq=0, state="Free running")
            )
            rows.append(
                dict(
                    t=round(i * dt * 1000, 3),
                    seq=i + 1,
                    offset=observation,
                    truth=x,
                    **diag
                )
            )
            y += drift * dt + wander[i]
            x += (y + diag["freq"]) * dt
        result[mode] = rows
    return result
