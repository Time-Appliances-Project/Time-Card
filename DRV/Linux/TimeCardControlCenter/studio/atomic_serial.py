# SPDX-License-Identifier: MIT
"""MAC-SA53 C3 frames, with per-session tagged reads and one setting per review."""

import functools
import operator
import re
import time

IDENTITY = ("device?", "pn?", "serial?", "swrev?", "hwrev?")
PARAMETERS = [
    "Alarms",
    "PpsInDetected",
    "TotalRuntime",
    "TotalLocktime",
    "Locked",
    "TimeOfDay",
    "DisciplineLocked",
    "PpsOffset",
    "PpsWidth",
    "CableDelay",
    "Disciplining",
    "PpsSource",
    "TauPps0",
    "PpsQErr",
    "PhaseLimit",
    "JamSyncing",
    "Phase",
    "LastCorrection",
    "TauPps1",
    "PhaseMetering",
    "DisciplineThresholdPps0",
    "DisciplineThresholdPps1",
    "LaserTempSet",
    "OscTuning",
    "OvenCurrent",
    "DCSignal",
    "AnalogTuning",
    "Temperature",
    "DigitalTuning",
    "PowerSupply",
    "AnalogTuningEnabled",
    "EffectiveTuning",
    "LockProgress",
    "DisciplineTuning",
]
LIMITS = {
    "PpsSource": (0, 1, 1),
    "Disciplining": (0, 1, 1),
    "TimeOfDay": (0, 4294967295, 1),
    "PpsOffset": (-83886080, 83886080, 10),
    "PpsWidth": (100, 83886080, 10),
    "CableDelay": (-500000000, 500000000, 1),
    "TauPps0": (10, 45000, 1),
    "TauPps1": (10, 45000, 1),
    "PpsQErr": (-1000000, 1000000, 1),
    "PhaseLimit": (-1000000, 1000000, 1),
    "DisciplineThresholdPps0": (1, 1000, 1),
    "DisciplineThresholdPps1": (1, 1000, 1),
    "DigitalTuning": (-20000000, 20000000, 1),
    "PhaseMetering": (0, 1, 1),
    "AnalogTuningEnabled": (0, 1, 1),
}


def check(body):
    return f"{functools.reduce(operator.xor, body.encode('ascii'), 0):02X}"


class Clock:
    def __init__(self):
        self.sequence = 0
        self.pending = {}
        self.values = {}

    def read(self, key, expected=None):
        if key not in IDENTITY and key not in PARAMETERS:
            raise ValueError("Unsupported SA.53 query.")
        self.sequence = self.sequence % 255 + 1
        tag = f"#{self.sequence:02X}"
        command = key + tag if key in IDENTITY else f"get{tag},{key}"
        self.pending[tag] = (key, time.monotonic(), expected)
        self.values.pop(key, None)
        return ("{" + command + "|" + check(command) + "}").encode("ascii")

    def reply(self, frame):
        body, sep, checksum = frame.decode("ascii").rpartition("|")
        if (
            not sep
            or not re.fullmatch(r"#[0-9a-fA-F]{2}[=!][ -~]*", body)
            or checksum.upper() != check(body)
        ):
            raise ValueError("Bad SA.53 response.")
        token = self.pending.pop(body[:3].upper(), None)
        if token is None or time.monotonic() - token[1] > 3:
            return "SA.53 unmatched   " + body
        key, stamp, expected = token
        value = body[4:].strip().strip('"')
        if body[3] == "!":
            return f"SA.53 rejected {key}   {value}"
        if key == "device?":
            self.values.clear()
        self.values[key] = (value, stamp)
        result = f"SA.53   {key}   {value}"
        if expected is not None:
            result += "   verified" if value == str(expected) else "   readback differs"
        return result

    def command(self, name, value=0):
        device = self.values.get("device?")
        if (
            not device
            or not re.search(r"SA[. -]?53", device[0], re.IGNORECASE)
            or time.monotonic() - device[1] > 180
        ):
            raise ValueError("Query SA.53 device? first.")
        if name == "ackalm" and 0 < value <= 0xFFFFFFFF:
            name += f",{value}"
        elif name not in ("store", "load", "sync"):
            raise ValueError("Unsupported operation or invalid alarm mask.")
        self.values.clear()
        self.pending.clear()
        return ("{" + name + "}").encode("ascii")

    def review(self, key, value):
        device = self.values.get("device?")
        reading = self.values.get(key)
        if (
            not device
            or not re.search(r"SA[. -]?53", device[0], re.IGNORECASE)
            or time.monotonic() - device[1] > 180
        ):
            raise ValueError("Query SA.53 device? first. Verify the 57600 baud port.")
        if key not in LIMITS or not reading or time.monotonic() - reading[1] > 30:
            raise ValueError("Query the selected writable setting first.")
        lo, hi, step = LIMITS[key]
        if not lo <= value <= hi or value % step:
            raise ValueError(f"Use {lo} to {hi} in steps of {step}.")
        return device, reading

    def apply(self, key, value, review):
        if review != self.review(key, value):
            raise ValueError("Clock state changed. Read again.")
        return f"{{set,{key},{value}}}".encode("ascii") + self.read(key, value)
