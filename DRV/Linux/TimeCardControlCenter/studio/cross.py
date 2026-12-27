# SPDX-License-Identifier: MIT
"""Linux x86-64 cross timestamps for the timing workspace worker."""

import errno
import fcntl
import struct
import time
from collections import namedtuple

CLOCK_MONOTONIC_RAW = time.CLOCK_MONOTONIC_RAW
_Pair = namedtuple("_Pair", "system_ns phc_minus_system_ns delay_ns method")


def _stamp(buf, pos):
    sec, nsec = struct.unpack_from("=qI", buf, pos)
    if not 0 <= nsec < 1_000_000_000 or sec < 0:
        raise ValueError("Invalid PTP timestamp")
    return sec * 1_000_000_000 + nsec


def precise_cross_timestamp(fd):
    data = bytearray(64)
    fcntl.ioctl(fd, 0xC0403D08, data)
    phc, raw = _stamp(data, 0), _stamp(data, 32)
    if not phc or not raw:
        raise OSError(errno.EOPNOTSUPP, "Missing precise timestamp")
    return _Pair(raw, phc - raw, 0, "PTP_SYS_OFFSET_PRECISE")


def extended_cross_timestamp(fd, clockid):
    if clockid != 0:
        # Older kernels may ignore a requested non-default clock domain.
        raise OSError(errno.EOPNOTSUPP, "Use the realtime sandwich")
    data = bytearray(16 + 25 * 48)
    struct.pack_into("=I", data, 0, 9)
    fcntl.ioctl(fd, 0xC4C03D09, data)
    samples = []
    for i in range(9):
        left, phc, right = (_stamp(data, 16 + 48 * i + 16 * j) for j in range(3))
        if left and phc and 0 <= right - left < 10_000_000:
            mid = (left + right) // 2
            samples.append(
                _Pair(mid, phc - mid, right - left, "PTP_SYS_OFFSET_EXTENDED")
            )
    if not samples:
        raise ValueError("Unreliable extended clock read")
    return min(samples, key=lambda sample: sample.delay_ns)
