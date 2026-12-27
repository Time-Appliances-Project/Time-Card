# SPDX-License-Identifier: MIT
"""Bounded rotation and linear acceleration captures from a dedicated BNO08x."""

import errno
import fcntl
import math
import os
import re
import struct
import time
from pathlib import Path

import pose


def feature(report, seq, interval):
    if report not in (4, 5) or interval not in (0, 50000):
        raise ValueError("Unsupported feature")
    return struct.pack("<HBBBB3xI8x", 21, 2, seq, 0xFD, report, interval)


def length(header):
    if len(header) != 4 or header[2] > 5:
        raise ValueError("Invalid SHTP header")
    size = int.from_bytes(header[:2], "little") & 0x7FFF
    if not 4 <= size <= 1024:
        raise ValueError("Invalid SHTP packet length")
    return size


def parse(packet):
    if len(packet) != length(packet[:4]):
        raise ValueError("Incomplete SHTP packet")
    if packet[2] != 3 or packet[1] & 0x80:
        return {}
    p = 4
    values = {}
    while p < len(packet):
        report = packet[p]
        width = {0xFB: 5, 1: 10, 2: 10, 3: 10, 4: 10, 5: 14, 6: 10, 14: 6}.get(report)
        if not width:
            break
        if p + width > len(packet):
            raise ValueError("Truncated sensor report")
        if report == 5:
            x, y, z, w = struct.unpack_from("<hhhh", packet, p + 4)
            if not 12000 < math.hypot(w, x, y, z) < 20000:
                raise ValueError("Bad rotation vector")
            values["quaternion"] = pose.unit((w, x, y, z))
            values["accuracy"] = packet[p + 2] & 3
        if report == 4:
            values["linear"] = [
                v / 256 for v in struct.unpack_from("<hhh", packet, p + 4)
            ]
        p += width
    return values


def burst(receive, send, now=time.monotonic, sleep=time.sleep):
    initial = receive()
    if length(initial[:4]) != len(initial):
        raise ValueError("Sensor did not return a full packet.")
    enabled = []
    result = []
    seq = 0
    try:
        for report in (4, 5):
            send(feature(report, seq, 50000))
            seq += 1
            enabled.append(report)
        start = now()
        while now() - start < 3 and len(result) < 160:
            sleep(0.01)
            try:
                packet = receive()
            except OSError as exc:
                if exc.errno in (errno.EREMOTEIO, errno.EAGAIN):
                    continue
                raise
            if packet:
                frame = parse(packet)
                if frame:
                    result.append(dict(frame, seconds=now() - start))
    finally:
        failed = []
        for report in enabled:
            try:
                send(feature(report, seq, 0))
            except OSError:
                failed.append(report)
            seq += 1
        if failed:
            raise OSError("Check sensor report shutdown for " + str(failed))
    if not any("quaternion" in r for r in result):
        raise ValueError("No rotation samples.")
    return result


def capture(card, pci, root, address):
    from device_ops import device

    bus = (card / "i2c").resolve(strict=True)
    if (
        address not in (0x4A, 0x4B)
        or not re.fullmatch("i2c-[0-9]+", bus.name)
        or pci not in bus.parents
    ):
        raise ValueError("Choose a supported card and IMU address.")
    mux = bus / (bus.name[4:] + "-0070")
    channel = (mux / "channel-3").resolve(strict=True)
    if not re.fullmatch("i2c-[0-9]+", channel.name) or pci not in channel.parents:
        raise ValueError("Missing IMU mux branch.")
    node = root / "class/i2c-dev" / channel.name
    if channel not in node.resolve().parents:
        raise ValueError("Unexpected adapter mapping.")
    fd = device(node, Path("/dev"), False)
    try:
        fcntl.flock(fd, fcntl.LOCK_NB | fcntl.LOCK_EX)
        fcntl.ioctl(fd, 0x0703, address)  # I2C_SLAVE respects kernel driver ownership.

        def receive():
            header = os.read(fd, 4)
            if header == bytes(4):
                return b""
            return os.read(fd, length(header))

        def send(packet):
            if os.write(fd, packet) != len(packet):
                raise OSError("Incomplete sensor command")

        return burst(receive, send)
    finally:
        os.close(fd)


def simulation():
    rows = []
    for i in range(60):
        t = i / 20
        q = pose.product(
            pose.axis(2, 40 * math.sin(2 * t)), pose.axis(0, 30 * math.cos(t))
        )
        w, x, y, z = [round(v * 16384) for v in q]
        msg = struct.pack("<BBBBhhhhH", 5, i, 3, 0, x, y, z, w, 0) + struct.pack(
            "<BBBBhhh", 4, i, 3, 0, i % 7, 1, 2
        )
        rows.append(
            dict(parse(struct.pack("<HBB", len(msg) + 4, 3, i) + msg), seconds=t)
        )
    return rows
