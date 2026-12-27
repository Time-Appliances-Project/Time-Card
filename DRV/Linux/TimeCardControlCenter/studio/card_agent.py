#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Linux Time Card Studio host. JSON lines over stdio, no listener or elevation."""

import json
import os
import re
import secrets
import stat
import sys
import time
from pathlib import Path

BDF = re.compile(r"[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]")
LIMIT = 262144
BOOL = (0, 1)
SIGNED = (-2147483648, 2147483647)
BOUNDS = {
    "nmea_enable": BOOL,
    "nmea_uart_polarity": BOOL,
    "nmea_correction_seconds": SIGNED,
    "nmea_message_disable_mask": (0, 255),
    "nmea_local_offset_minutes": (-839, 839),
    "tod_message_disable_mask": (0, 255),
    "tod_uart_polarity": BOOL,
    "tod_correction": SIGNED,
    "external_pps_polarity": BOOL,
    "internal_pps_polarity": BOOL,
    "external_pps_pulse_width": (1, 999),
    "external_pps_cable_delay": SIGNED,
    "internal_pps_cable_delay": SIGNED,
    "irig_input_cable_delay": SIGNED,
    "irig_output_control_bits": (0, 0x07FFFFFF),
    "irig_output_mode": (0, 2),
    "irig_input_mode": (0, 2),
    "irig_input_code": (0, 7),
    "irig_b_mode": (0, 7),
    "irig_input_manual_year": (1970, 2069),
    "irig_output_am": BOOL,
    "irig_input_am": BOOL,
    "dcf_input_air_delay": SIGNED,
}
CHOICES = {
    "clock_source": "available_clock_sources",
    "tod_protocol": "available_tod_protocols",
    "tod_gnss": "available_tod_gnss",
    "nmea_gnss": "available_nmea_gnss",
    "nmea_baud_rate": "available_nmea_baud_rates",
    "tod_baud_rate": "available_tod_baud_rates",
}
for idx in range(1, 5):
    BOUNDS[f"freq{idx}/seconds"] = (0, 255)
    BOUNDS[f"gen{idx}/repeat_count"] = (0, 0xFFFFFFFF)
    BOUNDS[f"gen{idx}/cable_delay"] = SIGNED

INFO = [
    "serialnum",
    "gnss_sync",
    "utc_tai_offset",
    "clock_status_offset",
    "clock_status_drift",
    "tod_errors",
    "nmea_errors",
    "optional_image_contract",
    "irig_input_mode",
    "irig_output_mode",
    "irig_b_mode",
    "irig_input_code",
    "irig_input_error",
    "irig_output_error",
    "dcf_input_error",
    "dcf_output_error",
    "dcf_input_bit_position",
]
for idx in range(1, 5):
    INFO.extend([f"freq{idx}/frequency", f"gen{idx}/running", f"gen{idx}/start"])


def read(path):
    try:
        with path.open() as f:
            return f.read(4096).strip()
    except (OSError, UnicodeError):
        return None


def numeric(value):
    return int(value, 16 if value.lower().startswith("0x") else 10)


def normalize(value):
    return " ".join(value.split())


def signal(value):
    if value == "0":
        return value
    if not re.fullmatch(r"\d+ \d+ \d+ [01]", value):
        raise ValueError("Use period_ns duty_percent phase_ns polarity, or 0 to stop.")
    period, duty, phase, polarity = map(int, value.split())
    if not (100 <= period <= 10**12 and 1 <= duty <= 99 and 0 <= phase < period):
        raise ValueError(
            "Check period (100 ns to 1000 s), duty (1 to 99%) and phase below period."
        )
    return f"{period} {duty} {phase} {polarity}"


def safe_value(field, value, spec):
    if (
        not isinstance(value, str)
        or not value.isascii()
        or len(value) > 96
        or not value.isprintable()
    ):
        raise ValueError("Invalid setting.")
    value = normalize(value)
    if spec.get("choices"):
        if value not in spec["choices"]:
            raise ValueError("Setting is not advertised by this card.")
        return value
    if field.endswith("/signal"):
        return signal(value)
    if field.endswith("/multi_intensity"):
        if (
            not re.fullmatch(r"\d+ \d+ \d+", value)
            or max(map(int, value.split())) > 255
        ):
            raise ValueError("Use three color intensities from 0 through 255.")
        return " ".join(str(int(v)) for v in value.split())
    if "range" not in spec or not re.fullmatch(r"-?[0-9]+|0[xX][0-9a-fA-F]+", value):
        raise ValueError("Expected an integer within the device limits.")
    lo, hi = spec["range"]
    number = numeric(value)
    if not lo <= number <= hi:
        raise ValueError(f"Allowed range is {lo} through {hi}.")
    return str(number)


def phc(card):
    link = card / "ptp"
    path = link.resolve(strict=True)
    if not re.fullmatch("ptp[0-9]+", path.name):
        raise ValueError("Missing PHC")
    fd = os.open("/dev/" + path.name, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        device = os.fstat(fd)
        if (
            not stat.S_ISCHR(device.st_mode)
            or read(path / "dev")
            != f"{os.major(device.st_rdev)}:{os.minor(device.st_rdev)}"
        ):
            raise ValueError("PHC identity changed.")

        def pair():
            before = time.time_ns()
            clock = time.clock_gettime_ns((~fd << 3) | 3)
            after = time.time_ns()
            return after - before, clock, (before + after) // 2

        width, clock, mid = min(pair() for _ in range(5))
        if not 0 <= width < 10000000:
            raise ValueError("Unreliable PHC read window.")
        result = {"clock_ns": clock, "bracket_ns": width, "raw_delta_ns": clock - mid}
        tai = int(read(card / "utc_tai_offset") or -1)
        if 0 < tai <= 100:
            result["offset_ns"] = clock - mid - tai * 10**9
        return result
    finally:
        os.close(fd)


class Agent:
    def __init__(self, control=False, root=Path("/sys")):
        self.root = root
        self.control = control
        self.pending = None

    def inventory(self):
        devices = {}
        for link in sorted((self.root / "class/timecard").glob("ocp*")):
            if not re.fullmatch(r"ocp\d+", link.name):
                continue
            path = link.resolve()
            pci = next(
                (parent for parent in path.parents if BDF.fullmatch(parent.name)), None
            )
            if pci is None or not path.is_dir():
                continue
            st = path.stat()
            identity = f"{link.name}@{pci.name}#{st.st_ino}"
            devices[identity] = (path, pci)
        return devices

    def connected(self, service):
        pair = self.inventory().get(service)
        if not pair:
            raise ValueError(
                "Card unavailable or reconnected. Rescan and select it again."
            )
        return pair

    def inspect(self, service):
        card, pci = self.connected(service)
        vendor, device = read(pci / "vendor"), read(pci / "device")
        writable = self.control and (vendor, device) in {
            ("0x1d9b", "0x0400"),
            ("0x18d4", "0x1008"),
            ("0x2163", "0x1008"),
            ("0x1ad7", "0xa000"),
        }
        settings, values, paths = {}, {}, {}

        def add(field, path, **spec):
            value = read(path)
            if value is None:
                return
            values[field] = normalize(value)
            if not spec or not writable or not os.access(path, os.W_OK):
                return
            if "choices" in spec and not spec["choices"]:
                return
            if not path.resolve().is_relative_to(pci):
                return
            settings[field] = spec
            paths[field] = path

        for tty in ("ttyGNSS", "ttyGNSS2", "ttyMAC", "ttyNMEA"):
            link = card / tty
            if link.is_symlink() and pci in link.resolve().parents:
                values[tty] = link.resolve().name
            elif link.is_file():
                add(tty, link)
        for name in INFO:
            add(name, card / name)
        for name, limits in BOUNDS.items():
            add(name, card / name, range=limits)
        for name, options in CHOICES.items():
            add(name, card / name, choices=(read(card / options) or "").split())
        routes = [
            f"{direction}: {item}"
            for direction, attr in [("IN", "inputs"), ("OUT", "outputs")]
            for item in (read(card / ("available_sma_" + attr)) or "").split()
        ]
        for idx in range(1, 5):
            add("sma" + str(idx), card / ("sma" + str(idx)), choices=routes)
            field = f"gen{idx}/signal"
            add(
                field,
                card / field,
                format="period_ns duty_% phase_ns polarity   •   0 stops",
            )
        for node in (self.root / "class/leds").glob("timecard-*:rgb:indicator-*"):
            if pci not in node.resolve().parents:
                continue
            label = "LED/" + node.name.split("indicator-")[-1] + "/"
            add(label + "multi_index", node / "multi_index")
            add(
                label + "multi_intensity",
                node / "multi_intensity",
                format="Three values in multi_index order",
            )
            for flag in ("fault", "short", "open", "short_fault", "open_fault"):
                add(label + flag, node / flag)
            limit = read(node / "max_brightness")
            if limit and limit.isdigit():
                add(
                    label + "brightness",
                    node / "brightness",
                    range=(0, min(int(limit), 255)),
                )
        for category, pattern in [
            ("class/hwmon", "hwmon*"),
            ("bus/iio/devices", "iio:device*"),
            ("bus/i2c/devices", "*-00??"),
        ]:
            for node in (self.root / category).glob(pattern):
                if pci not in node.resolve().parents:
                    continue
                label = category.split("/")[1] + "/" + node.name + "/"
                add(label + "name", node / "name")
                if category == "bus/iio/devices":
                    from pose import quaternion, vibration

                    try:
                        scale = float(read(node / "in_accel_scale") or "nan")
                        accel = [
                            float((node / f"in_accel_{axis}_raw").read_text()) * scale
                            for axis in "xyz"
                        ]
                        values[label + "vibration"] = str(
                            vibration(accel, quaternion(node))
                        )
                    except (OSError, ValueError, OverflowError):
                        pass
                if category == "class/hwmon":
                    for sensor in node.glob("*_input"):
                        if re.fullmatch(
                            r"(?:temp|in|power|curr|humidity)\d+_input", sensor.name
                        ):
                            add(label + sensor.name, sensor)
        try:
            timing = phc(card)
        except (OSError, ValueError) as exc:
            timing = {"error": str(exc)}
        return {
            "service": service,
            "pci": pci.name,
            "vendor": vendor,
            "device": device,
            "values": values,
            "settings": settings,
            "timing": timing,
        }, paths

    def call(self, op, service=None, **args):
        if op in (
            "oscillator",
            "art_eeprom",
            "save_coarse",
            "adjust",
            "motion",
            "bus_read",
            "indicator",
            "review_flash",
            "flash",
        ):
            from device_ops import operation

            return operation(self, op, service, args)
        if op == "cards":
            return list(self.inventory())
        if op == "inspect":
            return self.inspect(service)[0]
        if op == "cancel":
            self.pending = None
            return {}
        if op == "prepare":
            self.pending = None
            data, paths = self.inspect(service)
            field = args["field"]
            if field not in paths:
                raise ValueError("Read-only, unavailable or unsupported control.")
            value = safe_value(field, args["value"], data["settings"][field])
            token = secrets.token_hex(24)
            old = data["values"][field]
            group = field.partition("/")[0]
            guard = {
                key: v
                for key, v in data["values"].items()
                if key in ("serialnum", "optional_image_contract", field)
                or (group.startswith("gen") and key.startswith(group + "/"))
            }
            self.pending = (
                token,
                service,
                field,
                old,
                value,
                paths[field].resolve(),
                guard,
                time.monotonic() + 90,
            )
            return {
                "token": token,
                "service": service,
                "before": old,
                "after": value,
                "field": field,
            }
        if op != "apply" or not self.pending:
            raise ValueError("Review required.")
        pending, self.pending = self.pending, None
        token, owner, field, old, value, path, guard, expiry = pending
        if service != owner or token != args.get("token") or time.monotonic() > expiry:
            raise ValueError("Review expired or card changed.")
        data, paths = self.inspect(service)
        if (
            field not in paths
            or paths[field].resolve() != path
            or any(data["values"].get(k) != v for k, v in guard.items())
        ):
            raise ValueError("Hardware state changed since review.")
        if value != safe_value(field, value, data["settings"][field]):
            raise ValueError("Setting is no longer available.")
        with path.open("w", encoding="ascii") as stream:
            stream.write(value + "\n")
        result = self.inspect(service)[0]
        actual = result["values"].get(field, "")
        if field.endswith("/signal"):
            running = result["values"].get(field.replace("/signal", "/running"))
            ok = (
                running == "0"
                if value == "0"
                else running == "1" and " ".join(actual.split()[:4]) == value
            )
        elif "range" in data["settings"][field]:
            ok = bool(actual) and numeric(actual) == int(value)
        else:
            ok = actual.lower() == value.lower()
        if not ok:
            raise ValueError(
                "Write completed but readback differs. Inspect the card before retrying."
            )
        return result


def serve():
    if sys.argv[1:] not in ([], ["--control"]):
        raise SystemExit("Usage: card_agent.py [--control]")
    agent = Agent(bool(sys.argv[1:]))
    while line := sys.stdin.buffer.readline(LIMIT + 1):
        if len(line) > LIMIT or not line.endswith(b"\n"):
            break
        try:
            data = agent.call(**json.loads(line))
            reply = {"protocol": 1, "ok": True, "data": data}
        except (ValueError, LookupError, OSError, TypeError, AttributeError) as exc:
            reply = {"protocol": 1, "ok": False, "error": str(exc)}
        print(json.dumps(reply, allow_nan=False), flush=True)


if __name__ == "__main__":
    serve()
