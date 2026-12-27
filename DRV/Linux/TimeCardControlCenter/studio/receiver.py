# SPDX-License-Identifier: MIT
"""Bounded mixed UBX, NMEA and ASCII stream parser."""

import functools
import operator
import struct
import time
from collections import Counter

from atomic_serial import Clock


def checksum(payload):
    a = b = 0
    for n in payload:
        a = (a + n) & 255
        b = (b + a) & 255
    return bytes([a, b])


def ubx(cls, msg, body):
    frame = struct.pack("<BBH", cls, msg, len(body)) + body
    return b"\xb5\x62" + frame + checksum(frame)


# Same configuration database keys as the Windows receiver console.
RATES = {
    "Measurement interval (ms)": (0x30210001, 100, 60000),
    "Navigation cycles": (0x30210002, 1, 127),
    "UART1 NAV-PVT": (0x20910007, 0, 255),
    "UART1 GGA": (0x209100BB, 0, 255),
    "UART1 GSA": (0x209100C0, 0, 255),
    "UART1 GSV": (0x209100C5, 0, 255),
    "UART1 RMC": (0x209100AC, 0, 255),
    "UART1 ZDA": (0x209100D9, 0, 255),
    "UART1 NAV-TIMEGPS": (0x20910048, 0, 255),
    "UART1 NAV-TIMELS": (0x20910061, 0, 255),
    "UART1 NAV-TIMEUTC": (0x2091005C, 0, 255),
    "UART1 TIM-SVIN": (0x20910098, 0, 255),
}
SYSTEMS = ["GPS", "SBAS", "Galileo", "BeiDou", "IMES", "QZSS", "GLONASS", "NavIC"]


def read_rate(name):
    return ubx(6, 0x8B, struct.pack("<II", 0, RATES[name][0]))


def write_rate(name, value, reading):
    key, low, high = RATES[name]
    if not reading or reading[0] != name or time.monotonic() - reading[2] > 30:
        raise ValueError("Read this setting again before changing it.")
    if not low <= value <= high:
        raise ValueError(f"Choose a value between {low} and {high}.")
    size = 2 if key >> 28 == 3 else 1
    return ubx(6, 0x8A, struct.pack("<II", 256, key) + value.to_bytes(size, "little"))


def rate_reply(body):
    if len(body) >= 9 and body[:4] == bytes([1, 0, 0, 0]):
        key = struct.unpack_from("<I", body, 4)[0]
        for name, (allowed, _, _) in RATES.items():
            if key == allowed and len(body) == (10 if key >> 28 == 3 else 9):
                return name, int.from_bytes(body[8:], "little"), time.monotonic()
    raise ValueError("Unsupported configuration response.")


def sample():
    entries = [
        struct.pack(
            "<BBBbhhI",
            [0, 2, 3, 6][i % 4],
            i + 1,
            26 + i,
            15 + ((i * 23) % 64),
            i * 28,
            0,
            0x0C if i % 3 else 4,
        )
        for i in range(12)
    ]
    return (
        ubx(10, 4, b"Simulated receiver")
        + ubx(1, 0x35, bytes([0, 0, 0, 0, 1, len(entries), 0, 0]) + b"".join(entries))
        + ubx(13, 1, struct.pack("<IIiHH", 1234000, 0, -412, 2200, 0))
    )


def decode(cls, msg, body, state):
    if (cls, msg) == (6, 0x8B):
        from ubx_config import FIELDS, parse

        if len(body) >= 8 and int.from_bytes(body[4:8], "little") in FIELDS:
            values = parse(body)
            state.config = (values, time.monotonic())
            return "RAM   " + "   ".join(
                f"{FIELDS[k][0]} {v}" for k, v in values.items()
            )
        state.rate = rate_reply(body)
        return f"RAM   {state.rate[0]} = {state.rate[1]}"
    if cls == 5 and msg in (0, 1) and len(body) == 2:
        return ("ACK" if msg else "NAK") + f"  {body[0]:02X}/{body[1]:02X}"
    if (cls, msg) == (1, 0x20) and len(body) == 16:
        tow, fract, week, leaps, valid, acc = struct.unpack("<IihbBI", body)
        return f"NAV-TIMEGPS   week {week}   {tow} ms + {fract} ns   leap seconds {leaps}   accuracy {acc} ns   valid flags {valid:#x}"
    if (cls, msg) == (1, 0x21) and len(body) == 20:
        _, acc, frac, y, m, d, h, minute, sec, valid = struct.unpack("<IIiH6B", body)
        return f"NAV-TIMEUTC   {y:04}-{m:02}-{d:02} {h:02}:{minute:02}:{sec:02} + {frac} ns   accuracy {acc} ns   UTC valid {bool(valid & 4)}"
    if (cls, msg) == (1, 0x26) and len(body) == 24:
        current, change, seconds = struct.unpack_from("<bxb i", body, 9)
        return f"NAV-TIMELS   leap seconds {current}   change {change:+}   event in {seconds} s   valid flags {body[23]:#x}"

    if (cls, msg) == (1, 7) and len(body) >= 84:
        lon, lat, _, alt, hacc, vacc = struct.unpack_from("<iiiiII", body, 24)
        return f"NAV-PVT   {lat / 1e7:.7f}, {lon / 1e7:.7f}   MSL {alt / 1000:.3f} m   accuracy H/V {hacc}/{vacc} mm   fix {body[20]}   valid {body[21] & 1}   used {body[23]}   time accuracy {struct.unpack_from('<I', body, 12)[0]} ns"
    if (cls, msg) == (1, 0x35) and len(body) >= 8:
        count = body[5]
        if len(body) != 8 + count * 12:
            raise ValueError("Bad NAV-SAT length")
        entries = []
        stars = []
        strength = []
        counts = Counter()
        for index in range(count):
            gnss, sv, cno, el, az, _, flags = struct.unpack_from(
                "<BBBbhhI", body, 8 + index * 12
            )
            name = SYSTEMS[gnss] if gnss < len(SYSTEMS) else str(gnss)
            counts[name] += 1
            if 0 <= el <= 90 and 0 <= az <= 360:
                stars.append(
                    (
                        ("GSEBIJRN"[gnss] if gnss < 8 else "?") + str(sv),
                        el,
                        az,
                        bool(flags & 8),
                    )
                )
            if cno:
                strength.append(cno)
            entries.append(
                f"{name} {sv}   quality {flags & 7}   {az}° az  {el}° el  {cno} dB-Hz  {'used' if flags & 8 else 'tracked'}"
            )
        state.stars = stars
        state.summary = "   ".join(f"{name} {n}" for name, n in counts.items())
        if strength:
            state.summary += f"   •   {sum(strength) / len(strength):.1f} dB-Hz mean"
        return "NAV-SAT   " + str(count) + " visible\n" + "\n".join(entries)
    if (cls, msg) == (0x0D, 1) and len(body) >= 16:
        tow, _, err, week = struct.unpack_from("<IIiH", body)
        return f"TIM-TP   week {week}   {tow} ms   quantization {err} ps"
    if (cls, msg) == (1, 0x3B) and len(body) >= 40:
        return f"NAV-SVIN   {struct.unpack_from('<I', body, 8)[0]} s   valid {body[36]}   active {body[37]}"
    if (cls, msg) == (10, 0x38):
        if len(body) < 4 or len(body) != 4 + 24 * body[1]:
            raise ValueError("Truncated RF blocks.")
        rows = []
        for i in range(4, len(body), 24):
            noise, agc = struct.unpack_from("<HH", body, i + 12)
            rows.append(
                f"RF {body[i]}   antenna {body[i + 2]}   power {body[i + 3]}   jamming state {body[i + 1] & 3} level {body[i + 16]}   noise {noise}   AGC {agc}"
            )
        return "MON-RF   " + "\n".join(rows)
    if (cls, msg) == (10, 4):
        return "MON-VER   " + " ".join(
            body.replace(b"\0", b" ").decode("ascii", "replace").split()
        )
    return f"UBX {cls:02X}/{msg:02X}   {len(body)} bytes"


class Decoder:
    def __init__(self):
        self.buffer = bytearray()
        self.bad = 0
        self.stars = []
        self.summary = ""
        self.rate = None
        self.config = None
        self.clock = Clock()

    def feed(self, data):
        self.buffer.extend(data)
        out = []
        b = self.buffer
        while b:
            if b.startswith(b"["):
                end = b.find(b"]")
                if end < 0 and len(b) <= 8192 and b"\n" not in b:
                    break
                if end > 0 and b[1:2] in (b"#", b"!", b"=", b">"):
                    try:
                        frame = bytes(b[1:end])
                        out.append(
                            self.clock.reply(frame)
                            if frame.startswith(b"#")
                            else "SA.53   " + frame.decode("ascii")
                        )
                    except ValueError:
                        self.bad += 1
                    del b[: end + 1]
                    continue
            if b.startswith(b"\xb5\x62"):
                if len(b) < 6:
                    break
                size = int.from_bytes(b[4:6], "little") + 8
                if size > 16384:
                    self.bad += 1
                    del b[0]
                    continue
                if len(b) < size:
                    break
                if checksum(b[2 : size - 2]) != b[size - 2 : size]:
                    self.bad += 1
                    del b[:2]
                    continue
                try:
                    out.append(decode(b[2], b[3], b[6 : size - 2], self))
                except ValueError:
                    self.bad += 1
                del b[:size]
                continue
            start = b.find(b"\xb5\x62")
            newline = b.find(b"\n")
            if 0 < start and (newline < 0 or start < newline):
                del b[:start]
                continue
            if newline < 0:
                if len(b) > 8192:
                    del b[:-1]
                    self.bad += 1
                break
            line = bytes(b[:newline]).strip()
            del b[: newline + 1]
            if line.startswith(b"$"):
                payload, sep, check = line[1:].partition(b"*")
                if (
                    not sep
                    or f"{functools.reduce(operator.xor, payload, 0):02X}".encode()
                    != check.upper()
                ):
                    self.bad += 1
                    continue
            if line:
                out.append(line.decode("ascii", "replace").replace("\0", " "))
        return out
