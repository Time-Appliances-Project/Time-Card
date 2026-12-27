# SPDX-License-Identifier: MIT
"""Typed u-blox configuration database groups using the Windows receiver keys."""

import struct
import time
from decimal import Decimal, InvalidOperation

GROUPS = {
    "Navigation": [
        ("Motion model", 0x20110021, 0, 12),
        ("Time reference", 0x20210003, 0, 4),
    ],
    "Signals": [
        (label, 0x10310000 + key, 0, 1)
        for label, key in zip(
            ["GPS", "SBAS", "Galileo", "BeiDou", "QZSS", "GLONASS"],
            [31, 32, 33, 34, 36, 37],
            strict=True,
        )
    ],
    "Time pulse": [
        ("Enabled", 0x10050007, 0, 1),
        ("GNSS sync", 0x10050008, 0, 1),
        ("Use locked", 0x10050009, 0, 1),
        ("Align TOW", 0x1005000A, 0, 1),
        ("Rising", 0x1005000B, 0, 1),
        ("Time grid", 0x2005000C, 0, 5),
        ("Period µs", 0x40050002, 1, 4294967295),
        ("Width µs", 0x40050004, 0, 4294967295),
        ("Locked period µs", 0x40050003, 1, 4294967295),
        ("Locked width µs", 0x40050005, 0, 4294967295),
        ("Period mode", 0x20050023, 0, 0),
        ("Length mode", 0x20050030, 1, 1),
    ],
    "Position": [
        ("Mode", 0x20030001, 0, 2),
        ("Coordinates", 0x20030002, 0, 1),
        ("Latitude", 0x40030009, -900000000, 900000000),
        ("Longitude", 0x4003000A, -1800000000, 1800000000),
        ("Height", 0x4003000B, -2147483648, 2147483647),
        ("Latitude HP", 0x2003000C, -99, 99),
        ("Longitude HP", 0x2003000D, -99, 99),
        ("Height HP", 0x2003000E, -99, 99),
        ("Fix accuracy", 0x4003000F, 0, 4294967295),
        ("Survey seconds", 0x40030010, 0, 4294967295),
        ("Survey accuracy", 0x40030011, 0, 4294967295),
    ],
}
FIELDS = {
    key: (name, low, high)
    for items in GROUPS.values()
    for name, key, low, high in items
}


def size(key):
    return {1: 1, 2: 1, 3: 2, 4: 4}[key >> 28]


def encode(values):
    payload = bytearray()
    for k, x in values.items():
        name, lo, hi = FIELDS[k]
        if type(x) != int or not lo <= x <= hi:
            raise ValueError(f"{name} must be {lo} through {hi}.")
        payload.extend(struct.pack("<I", k))
        payload.extend(x.to_bytes(size(k), "little", signed=lo < 0))
    return bytes(payload)


def parse(body):
    if body[:4] != bytes([1, 0, 0, 0]):
        raise ValueError("Expected a RAM reply.")
    p = 4
    values = {}
    while p < len(body):
        if p + 4 > len(body):
            raise ValueError("Truncated key.")
        k = int.from_bytes(body[p : p + 4], "little")
        p += 4
        if k not in FIELDS or k in values or p + size(k) > len(body):
            raise ValueError("Invalid receiver key.")
        values[k] = int.from_bytes(
            body[p : p + size(k)], "little", signed=FIELDS[k][1] < 0
        )
        p += size(k)
    if not values:
        raise ValueError("Empty receiver reply.")
    return values


def coordinates(lat, lon, height):
    out = {}
    try:
        for i, raw in enumerate((lat, lon, height)):
            number = Decimal(str(raw))
            if not number.is_finite() or abs(number) > [90, 180, 21000000][i]:
                raise ValueError("Invalid coordinate.")
            units = round(number * (1000000000 if i < 2 else 10000))
            base = abs(units) // 100 * (-1 if units < 0 else 1)
            out[0x40030009 + i] = base
            out[0x2003000C + i] = units - base * 100
    except InvalidOperation as exc:
        raise ValueError("Use decimal coordinates.") from exc
    return out


def poll(group):
    from receiver import ubx

    return ubx(
        6,
        0x8B,
        bytes(4) + b"".join(struct.pack("<I", k) for _, k, _, _ in GROUPS[group]),
    )


def configure(group, changes, reading, persist=False):
    from receiver import ubx

    baseline, stamp = reading
    keys = {k for _, k, _, _ in GROUPS[group]}
    if (
        time.monotonic() - stamp > 90
        or set(baseline) != keys
        or not changes
        or not set(changes) <= keys
    ):
        raise ValueError("Read this receiver group again.")
    final = baseline | changes
    if group == "Signals" and not any(
        final[k] for k in (0x1031001F, 0x10310021, 0x10310022, 0x10310025)
    ):
        raise ValueError("Enable a primary constellation.")
    if group == "Navigation" and final[0x20110021] == 1:
        raise ValueError("Reserved dynamic model.")
    if group == "Time pulse":
        if final[0x20050023] != 0 or final[0x20050030] != 1:
            raise ValueError("Use period mode 0 and length mode 1.")
        for i in range(2):
            if not 0 < final[0x40050004 + i] < final[0x40050002 + i]:
                raise ValueError("Pulse width must be shorter than its period.")
    if group == "Position":
        mode = final[0x20030001]
        if mode == 2 and (not final[0x4003000F] or final[0x20030002] != 1):
            raise ValueError(
                "Fixed mode needs latitude, longitude, height and positive accuracy."
            )
        if mode == 1 and (not final[0x40030010] or not final[0x40030011]):
            raise ValueError("Survey requires time and accuracy.")
    return ubx(6, 0x8A, bytes([0, 7 if persist else 1, 0, 0]) + encode(changes)) + poll(
        group
    )
