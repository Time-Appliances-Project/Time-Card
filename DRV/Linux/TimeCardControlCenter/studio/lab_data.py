# SPDX-License-Identifier: MIT
"""Portable report, profile and telemetry operations."""

import csv
import io
import itertools
import json
import math
import re
import statistics
import struct
import zipfile
from datetime import datetime, timezone
from pathlib import Path

from card_agent import safe_value


def utc():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def distribution(values):
    samples = sorted(values)
    if not samples or not all(math.isfinite(x) for x in samples):
        raise ValueError("No valid data")
    return {
        "min": samples[0],
        "median": statistics.median(samples),
        "p95": samples[math.ceil(0.95 * len(samples)) - 1],
        "p99": samples[math.ceil(0.99 * len(samples)) - 1],
        "max": samples[-1],
        "sigma": statistics.pstdev(samples),
    }


def channels(data):
    # Store readings as integers in kernel units. Preserve large timestamps.
    sample = {
        k: v
        for k, v in data["timing"].items()
        if k in {"clock_ns", "offset_ns", "bracket_ns", "raw_delta_ns"}
        and isinstance(v, int)
    }
    units = {
        "temp": "m°C",
        "in": "mV",
        "power": "µW",
        "curr": "mA",
        "humidity": "m% RH",
    }
    for name, text in data["values"].items():
        if not re.fullmatch(r"-?[0-9]{1,20}", text):
            continue
        match = re.fullmatch(
            r"hwmon/([A-Za-z0-9_.-]+)/(temp|in|power|curr|humidity)([0-9]+)_input", name
        )
        if match:
            device, kind, index = match.groups()
            sample[f"{device} {kind}{index} ({units[kind]})"] = int(text)
        elif name.startswith("iio/") and name.endswith("/vibration"):
            sample[name.split("/")[1] + " vibration (mm/s²)"] = int(text)
        elif re.fullmatch(r"freq[1-4]/frequency", name):
            sample[name[:5] + " (Hz)"] = int(text)
    return sample


def table(rows):
    rows = list(rows)
    fields = ["clock_ns", "offset_ns", "bracket_ns", "raw_delta_ns"]
    fields.extend(sorted({key for _, t in rows for key in t if key not in fields}))
    out = io.StringIO()
    w = csv.writer(out)
    w.writerow(["utc", *fields])
    for instant, timing in rows:
        w.writerow([instant, *(timing.get(key) for key in fields)])
    return out.getvalue()


def report(data, rows):
    values = data["values"]
    clocks = [r["clock_ns"] for _, r in rows if "clock_ns" in r]
    checks = {
        "Device": data["vendor"] + " : " + data["device"],
        "PHC": (
            "Waiting for samples"
            if len(clocks) < 2
            else "Advancing"
            if all(b > a for a, b in itertools.pairwise(clocks))
            else "Discontinuity"
        ),
        "GNSS": values.get("gnss_sync", "Unavailable"),
        "Source": values.get("clock_source", "Unavailable"),
        "SMA connectors": sum(k.startswith("sma") for k in values),
        "NMEA output": values.get("nmea_enable", "Unavailable"),
        "I2C devices": sum(k.startswith("i2c/") for k in values),
        "Indicators": sum(k.endswith("/brightness") for k in values),
        "Sensors": sum(k.endswith("_input") for k in values),
        "UARTs": sum(k.startswith("tty") for k in values),
        "Configurable settings": len(data["settings"]),
    }
    for metric in ("bracket_ns", "offset_ns", "raw_delta_ns"):
        points = [t[metric] for _, t in rows if metric in t]
        if points:
            checks[metric] = distribution(points)
    return checks


def bundle(path, data, rows, events):
    # Omit host, PCI location, unique identifiers, device paths and raw serial data.
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as out:
        out.writestr("self-test.json", json.dumps(report(data, rows), indent=2))
        out.writestr("telemetry.csv", table(rows))
        out.writestr(
            "events.json",
            json.dumps([(stamp, event) for stamp, event in events], indent=2),
        )
        out.writestr("capabilities.json", json.dumps(sorted(data["values"]), indent=2))


def fingerprint(data):
    return {
        "pci": [data["vendor"], data["device"]],
        "image": data["values"].get("optional_image_contract"),
        "version": 1,
    }


def capture(data):
    # Changes that energize an output always need individual, separate approval.
    fields = {}
    for key, spec in data["settings"].items():
        if (
            key.endswith("/signal")
            or key.startswith(("LED/", "sma"))
            or key == "nmea_enable"
        ):
            continue
        try:
            fields[key] = safe_value(key, data["values"][key], spec)
        except ValueError:
            continue
    return dict(fingerprint(data), fields=fields)


def changes(data, profile):
    available = capture(data)["fields"]
    if not isinstance(profile, dict) or any(
        profile.get(k) != v for k, v in fingerprint(data).items()
    ):
        raise ValueError("Profile version, PCI identity or FPGA contract mismatch.")
    fields = profile.get("fields")
    if not isinstance(fields, dict) or not fields.keys() <= available.keys():
        raise ValueError("Profile includes unavailable or unsafe controls.")
    plan = []
    for key, raw in fields.items():
        value = safe_value(key, raw, data["settings"][key])
        if available[key] != value:
            plan.append((key, available[key], value))
    return plan


def firmware(path, device=None):
    if Path(path).stat().st_size > 64 * 1024 * 1024 + 16:
        raise ValueError("Image exceeds 64 MiB.")
    table = []
    for i in range(256):
        for _ in range(8):
            i = (i >> 1) ^ (0xA001 if i & 1 else 0)
        table.append(i)
    crc = 0xFFFF
    length = 0
    with open(path, "rb") as stream:
        header = stream.read(16)
        if len(header) != 16 or header[:4] != b"OCPC":
            raise ValueError(
                "Select a wrapped OCPC image. No raw image will be programmed."
            )
        vendor, product, size, revision, expected = struct.unpack(">HHIHH", header[4:])
        if device and (vendor, product) != device:
            raise ValueError("PCI identity mismatch.")
        while block := stream.read(65536):
            length += len(block)
            if length > 64 * 1024 * 1024:
                raise ValueError("Image too large.")
            for octet in block:
                crc = (crc >> 8) ^ table[(crc ^ octet) & 255]
    if not size or length != size or crc != expected:
        raise ValueError("Invalid OCPC length or CRC.")
    return f"OCPC    PCI {vendor:04x}:{product:04x}    Revision {revision}    {size:,} bytes    CRC {crc:04x} verified"


def tdc(events, period):
    if (
        not 1 <= period <= 10**12
        or len(events) < 2
        or any(b <= a for a, b in itertools.pairwise(events))
    ):
        raise ValueError(
            "Use increasing integer timestamps in ns and a positive period."
        )
    return [((n - events[0] + period // 2) % period) - period // 2 for n in events]


def paired(path, period, delay):
    """Start and stop must be two timestamps for the same cycle, in ns."""
    if not 1 <= period <= 10**12 or abs(delay) > 10**12:
        raise ValueError("Invalid period or delay.")
    if Path(path).stat().st_size > 16 * 1024 * 1024:
        raise ValueError("Choose a capture under 16 MiB.")
    out = []
    with open(path, encoding="utf-8-sig") as stream:
        for row in csv.reader(stream):
            if not row or (not out and row == ["start_ns", "stop_ns"]):
                continue
            if len(row) != 2:
                raise ValueError("Supply two columns, start_ns and stop_ns.")
            start, stop = map(int, row)
            if out and (start <= out[-1][0] or stop <= out[-1][1]):
                raise ValueError("Check the order of both channels.")
            interval = stop - start - delay
            out.append(
                (start, stop, interval, (interval + period // 2) % period - period // 2)
            )
            if len(out) > 250000:
                raise ValueError("Capture exceeds 250,000 pairs.")
    if not out:
        raise ValueError("No paired events.")
    return out


def replay(path):
    if Path(path).stat().st_size > 16 * 1024 * 1024:
        raise ValueError("Choose a capture under 16 MiB.")
    out = []
    with open(path, encoding="utf-8-sig") as f:
        for row in csv.reader(f):
            if not row:
                continue
            if not out and row[0].lower() in ("timestamp_ns", "timestamp", "time_ns"):
                continue
            out.append(int(row[0]))
            if len(out) > 250000:
                raise ValueError("Capture exceeds 250,000 events.")
    return out


class Simulator:
    def __init__(self):
        self.osc = {"fine": 2410, "coarse": 15100, "temperature_raw": 294, "control": 1}
        self.values = {
            "irig_output_mode": "1",
            "irig_input_mode": "1",
            "irig_input_code": "0",
            "irig_b_mode": "1",
            "LED/gnss1/open": "0",
            "LED/gnss1/short": "0",
            "i2c/2-0050/name": "24c08",
            "clock_source": "TOD",
            "gnss_sync": "SYNC",
            "utc_tai_offset": "37",
            "nmea_enable": "1",
            "nmea_baud_rate": "115200",
            "tod_protocol": "UBX",
            "tod_uart_polarity": "1",
            "external_pps_pulse_width": "100",
            "internal_pps_polarity": "1",
            "irig_input_cable_delay": "0",
            "dcf_input_air_delay": "0",
            "hwmon/lm75/temp1_input": "41230",
            "i2c/0-0048/name": "lm75",
            "ttyGNSS": "simulated",
            "LED/gnss1/multi_intensity": "0 180 30",
            "LED/gnss1/brightness": "160",
        }
        self.settings = {
            "clock_source": {"choices": ["TOD", "PPS", "PTP"]},
            "tod_protocol": {"choices": ["NMEA", "UBX", "TSIP"]},
            "nmea_baud_rate": {"choices": ["9600", "115200"]},
            "LED/gnss1/multi_intensity": {"format": "red green blue"},
            "LED/gnss1/brightness": {"range": [0, 255]},
        }
        from card_agent import BOUNDS

        for i in range(1, 5):
            self.values.update(
                {
                    f"gen{i}/signal": "1000000000 50 0 1",
                    f"gen{i}/running": "0",
                    f"freq{i}/seconds": "1",
                    f"freq{i}/frequency": "10000000",
                    f"sma{i}": "IN: PPS1",
                }
            )
            self.settings[f"sma{i}"] = {
                "choices": ["IN: PPS1", "OUT: PHC", f"OUT: GEN{i}"]
            }
            self.settings[f"gen{i}/signal"] = {
                "format": "period_ns duty_percent phase_ns polarity"
            }
        for key, value in BOUNDS.items():
            if key in self.values:
                self.settings[key] = {"range": value}
        self.pending = None
        self.i = 0

    def call(self, op, service=None, **args):
        if op == "cards":
            return ["Simulation"]
        if service != "Simulation" and op != "cancel":
            raise ValueError("Invalid simulated device.")
        if op == "motion":
            from sensor_hub import simulation

            return simulation()
        if op == "bus_read":
            if (
                args["node"] != "2-0050"
                or not 0 <= args["offset"] < 1024
                or not 1 <= args["length"] <= 256
                or args["offset"] + args["length"] > 1024
            ):
                raise ValueError("Choose the simulated 24c08 and an in-range window.")
            return (b"STUDIO DEMO 24C08" + bytes(range(256)) * 4)[
                args["offset"] : args["offset"] + args["length"]
            ].hex()
        if op == "indicator":
            from device_ops import led_test

            return led_test(self, service, args["channel"])
        if op == "art_eeprom":
            if args["size"] not in (256, 512):
                raise ValueError("Invalid size.")
            return (bytes(range(256)) * 2)[: args["size"]].hex()
        if op == "save_coarse":
            if args["before"] != self.osc["coarse"]:
                raise ValueError("Stale oscillator adjustment.")
            self.saved = self.osc["coarse"]
            return {"simulation": True, "requested": self.saved}
        if op == "adjust":
            from device_ops import BOUNDS as limits

            field = args["field"]
            if (
                self.osc[field] != args["before"]
                or not 0 <= args["value"] <= limits[field]
            ):
                raise ValueError("Stale or invalid oscillator adjustment.")
            self.osc[field] = args["value"]
        if op in ("oscillator", "adjust"):
            return self.osc.copy()
        if op == "prepare":
            key = args["field"]
            val = safe_value(key, args["value"], self.settings[key])
            self.pending = (key, val)
            return {
                "token": "demo",
                "before": self.values[key],
                "after": val,
                "field": key,
                "service": service,
            }
        if op == "apply" and args["token"] == "demo" and self.pending:
            key, val = self.pending
            self.pending = None
            self.values[key] = val
            if key.endswith("/signal"):
                self.values[key.replace("signal", "running")] = str(int(val != "0"))
        if op == "cancel":
            self.pending = None
        self.i += 1
        self.values["iio/demo/vibration"] = str(round(6 + 4 * math.sin(self.i / 5)))
        return {
            "values": self.values.copy(),
            "settings": self.settings,
            "service": service,
            "pci": "Demo",
            "vendor": "0x0000",
            "device": "0x0000",
            "timing": {
                "clock_ns": self.i * 10**9,
                "bracket_ns": 800 + 13 * self.i % 170,
                "offset_ns": round(
                    35 * math.sin(self.i / 3) + 10 * math.cos(self.i / 7)
                ),
            },
        }
