# SPDX-License-Identifier: MIT
"""Bounded Windows XML interchange and readback-verified profile application."""

import copy
import json
from xml.etree import ElementTree as ET

import lab_data as lab

SOURCES = {
    0: "NONE",
    1: "TOD",
    2: "IRIG",
    3: "PPS",
    4: "PTP",
    5: "RTC",
    6: "DCF",
    254: "REGS",
    255: "EXT",
}
ADVANCED = {
    "NmeaCorrectionSeconds": "nmea_correction_seconds",
    "NmeaLocalOffsetMinutes": "nmea_local_offset_minutes",
    "NmeaMessageDisableMask": "nmea_message_disable_mask",
}


def windows_export(data):
    values = data["values"]
    src = values.get("clock_source")
    available = {v: k for k, v in SOURCES.items()}
    if src not in available:
        raise ValueError("No Windows-compatible source selected.")
    # Interoperable legacy subset. Never invent a Windows ABI or image identifier.
    root = ET.Element("ConfigurationProfile")
    fields = {
        "Name": "Linux clock reference",
        "Description": "Clock source only",
        "HasClockSource": "true",
        "ClockSource": available[src],
    }
    for key, val in fields.items():
        ET.SubElement(root, key).text = str(val)
    return ET.tostring(root, encoding="unicode")


def load(text, data):
    if len(text) > 65536:
        raise ValueError("Profile exceeds 64 KiB.")
    text = text.lstrip("\ufeff \r\n\t")
    if not text.startswith("<"):
        return lab.changes(data, json.loads(text)), []
    if "<!" in text or "\x00" in text:
        raise ValueError("Unsupported XML declarations.")
    try:
        root = ET.fromstring(text)
    except ET.ParseError as exc:
        raise ValueError("Malformed XML profile.") from exc
    if root.tag != "ConfigurationProfile" or len({c.tag for c in root}) != len(root):
        raise ValueError("Expected a single Windows ConfigurationProfile.")
    if int(root.findtext("SchemaVersion", "0")) not in [0, 1, 2]:
        raise ValueError("Unsupported Windows schema.")

    def flag(key):
        value = root.findtext(key, "false").lower()
        if value not in ("true", "1", "false", "0"):
            raise ValueError("Invalid XML boolean.")
        return value in ("true", "1")

    if flag("HasFpgaImageIdentity") or int(root.findtext("RequiredFpgaCoreMask", "0")):
        raise ValueError(
            "This profile depends on a Windows FPGA identity or core mask that Linux cannot verify."
        )
    fields = {}
    notes = []
    if flag("HasClockSource"):
        fields["clock_source"] = SOURCES[int(root.findtext("ClockSource", "-1"))]
    if flag("HasNmea"):
        fields["nmea_baud_rate"] = str(int(root.findtext("NmeaBaud", "0")))
        if root.find("NmeaInverted") is not None:
            fields["nmea_uart_polarity"] = str(int(flag("NmeaInverted")))
        notes.append("NMEA enable requires separate review")
    if flag("HasNmeaAdvanced"):
        for key, target in ADVANCED.items():
            if root.find(key) is not None:
                fields[target] = str(int(root.findtext(key)))
        notes.append("NMEA GNSS selection omitted")
    for name in (
        "SignalGenerators",
        "Sma",
        "PpsEngines",
        "TimecodeEngines",
        "TodParser",
    ):
        if root.find(name) is not None and len(root.find(name)):
            notes.append(name + " requires separate review")
    if not fields:
        raise ValueError("No portable settings. " + ", ".join(notes))
    return lab.changes(data, dict(lab.fingerprint(data), fields=fields)), notes


def transact(agent, initial, plan):
    """Apply only the reviewed transition. Never undo a concurrent operator's edit."""
    service = initial["service"]
    identity = [initial.get(k) for k in ("pci", "vendor", "device")]

    def inspect():
        data = agent.call("inspect", service=service)
        if (
            data["service"] != service
            or [data.get(k) for k in ("pci", "vendor", "device")] != identity
            or any(
                data["values"].get(k) != initial["values"].get(k)
                for k in ("serialnum", "optional_image_contract")
            )
        ):
            raise ValueError("Card identity changed.")
        return data

    def actual_value(data, k):
        return lab.safe_value(k, data["values"].get(k), initial["settings"][k])

    def prepare(k, before, after):
        draft = agent.call("prepare", service=service, field=k, value=after)
        if lab.safe_value(
            k, draft.get("before"), initial["settings"][k]
        ) != before or any(
            draft.get(field) != v
            for field, v in {
                "field": k,
                "service": service,
                "after": after,
            }.items()
        ):
            agent.call("cancel")
            raise ValueError(f"{k} changed after review.")
        return draft["token"]

    def apply(k, token, target):
        agent.call("apply", service=service, token=token)
        if actual_value(inspect(), k) != target:
            raise ValueError(f"{k} did not verify.")

    current = inspect()
    if len({k for k, _, _ in plan}) != len(plan) or any(
        actual_value(current, k) != old for k, old, _ in plan
    ):
        raise ValueError("Settings changed. Review again.")
    saved = copy.deepcopy(plan)
    undo = []
    try:
        for key, old, value in saved:
            token = prepare(key, old, value)
            undo.append((key, old, value))
            apply(key, token, value)
        result = inspect()
        if any(actual_value(result, k) != v for k, _, v in plan):
            raise ValueError("Final readback differs.")
        return result
    except (OSError, ValueError, LookupError, RuntimeError, TypeError) as exc:
        failed = []
        for k, old, new in reversed(undo):
            try:
                actual = actual_value(inspect(), k)
                if actual == old:
                    continue
                if actual != new:
                    raise ValueError("Concurrent change")
                apply(k, prepare(k, new, old), old)
            except (OSError, ValueError, LookupError, RuntimeError, TypeError):
                failed.append(k)
        msg = (
            "Check these settings manually: " + ", ".join(failed)
            if failed
            else "Original settings verified."
        )
        raise ValueError(f"{exc} {msg}") from exc
