# SPDX-License-Identifier: MIT
"""Fused orientation and acceleration in the Time Card mesh frame."""

import math


def unit(q):
    norm = math.hypot(*q)
    if len(q) != 4 or not 1e-6 < norm < 1e7:
        raise ValueError("Invalid orientation quaternion.")
    return tuple(component / norm for component in q)


def product(a, b):
    w, x, y, z = a
    t, i, j, k = b
    return (
        w * t - x * i - y * j - z * k,
        w * i + x * t + y * k - z * j,
        w * j - x * k + y * t + z * i,
        w * k + x * j - y * i + z * t,
    )


def axis(index, degrees):
    angle = math.radians(degrees) / 2
    q = [math.cos(angle), 0, 0, 0]
    q[index + 1] = math.sin(angle)
    return q


def transform(q, v):
    return product(product(q, (0, *v)), (q[0], -q[1], -q[2], -q[3]))[1:]


def board(sensor):
    # Same mesh and WiWi sensor mounting as WiwiImuPose.
    return product(product(axis(0, -90), unit(sensor)), axis(2, 90))


def camera(q):
    x, _, z = transform(q, (1, 0, 0))
    nx, _, nz = transform(q, (0, 0, 1))
    azimuth = math.atan2(z, x) if x * x + z * z > 0.01 else math.atan2(-nx, nz)
    return product(axis(0, 21), axis(1, 72 + math.degrees(azimuth)))


def vibration(accel, q):
    x, y, z = transform(unit(q), accel)
    v = math.hypot(x, y, z - 9.80665)
    if not 0 <= v <= 1e5:
        raise ValueError("Invalid acceleration.")
    return round(1000 * v)


def quaternion(node):
    raw = (node / "in_rot_quaternion_raw").read_text()
    return unit([float(x) for x in raw.replace(",", " ").split()])
