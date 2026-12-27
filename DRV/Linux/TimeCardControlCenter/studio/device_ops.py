# SPDX-License-Identifier: MIT
"""Card-scoped operations for the Linux agent and the in-memory test bench."""

import fcntl
import hashlib
import os
import re
import secrets
import stat
import struct
import subprocess
import time
from pathlib import Path

from card_agent import read

ART = ("0x1ad7", "0xa000")
OFFSETS = {
    ART: 0x1000000,
    ("0x1d9b", "0x0400"): 0x400000,
    ("0x18d4", "0x1008"): 0x400000,
}
BOUNDS = {"fine": 4800, "coarse": 0x3FFFFF}
FIRMWARE = Path("/lib/firmware/time-card-studio")


def bridge(fd, field, value=None):
    # ptp_ocp.c uses pointer-sized READ ioctls and a pointer to u32 on write.
    if value is not None:
        if field not in BOUNDS or type(value) != int or not 0 <= value <= BOUNDS[field]:
            raise ValueError("Adjustment exceeds mRO-50 limits.")
        fcntl.ioctl(
            fd, 0x40044D03 if field == "fine" else 0x40044D04, struct.pack("=I", value)
        )
    block = bytearray(8)
    fcntl.ioctl(
        fd,
        0x80084D00
        + {"fine": 1, "coarse": 2, "temperature_raw": 5, "control": 6}[field],
        block,
    )
    return struct.unpack_from("=I", block)[0]


def device(path, root, readonly=True):
    fd = os.open(
        root / path.name,
        (os.O_RDONLY if readonly else os.O_RDWR) | os.O_NOFOLLOW | os.O_CLOEXEC,
    )
    st = os.fstat(fd)
    if (
        not stat.S_ISCHR(st.st_mode)
        or read(path / "dev") != f"{os.major(st.st_rdev)}:{os.minor(st.st_rdev)}"
    ):
        os.close(fd)
        raise ValueError("Device identity changed.")
    return fd


def eeprom(fd, size):
    if size not in (256, 512):
        raise ValueError("Choose a 256 or 512 byte ART EEPROM.")
    block = bytearray(size)
    fcntl.ioctl(fd, 0x80084D08 if size == 256 else 0x80084D09, block)
    return block.hex()


def save_coarse(fd, expected):
    if (
        type(expected) is not int
        or not 0 <= expected <= BOUNDS["coarse"]
        or bridge(fd, "coarse") != expected
    ):
        raise ValueError("Read the current coarse setting again before saving.")
    fcntl.ioctl(fd, 0x4D07)
    return {
        "requested": expected,
        "status": "Driver accepted the save request. Persistence has not been verified.",
    }


def art(card, field=None, value=None):
    node = (card / "mro50").resolve(strict=True)
    if not re.fullmatch(r"mro50\.\d+", node.name):
        raise ValueError("Missing mRO-50 bridge.")
    with os.fdopen(
        device(node, Path("/dev"), value is None or field == "eeprom"),
        "rb",
        buffering=0,
    ) as stream:
        if field == "eeprom":
            return eeprom(stream.fileno(), value)
        if field == "save_coarse":
            return save_coarse(stream.fileno(), value)
        if field is not None:
            return bridge(stream.fileno(), field, value)
        return {
            k: bridge(stream.fileno(), k)
            for k in ("fine", "coarse", "temperature_raw", "control")
        }


def dump(raw, offset, mode):
    if mode == "ASCII":
        return "".join(chr(x) if 32 <= x < 127 else "." for x in raw)
    fmt = {"Hex": "02X", "Decimal": "03d", "Binary": "08b"}[mode]
    return "\n".join(
        f"{offset + i:04X}   " + " ".join(format(x, fmt) for x in raw[i : i + 16])
        for i in range(0, len(raw), 16)
    )


def read_bus(agent, pci, node, offset, length):
    if (
        not re.fullmatch(r"\d+-00[0-7][0-9a-f]", node)
        or not 0 <= offset < 65536
        or not 1 <= length <= 256
        or offset + length > 65536
    ):
        raise ValueError(
            "Select a detected I2C device, a 16-bit offset and 1 to 256 bytes."
        )
    path = agent.root / "bus/i2c/devices" / node
    if pci not in path.resolve().parents:
        raise ValueError("Bus does not belong to this card.")
    # The kernel selects the mux channel for its child adapter. Avoid forcing a
    # transaction against an address owned by a kernel driver.
    for name in ("eeprom", "registers"):
        target = path / name
        if target.is_file() and pci in target.resolve().parents:
            with target.open("rb", buffering=0) as f:
                data = os.pread(f.fileno(), length, offset)
            if len(data) != length:
                raise ValueError("Short read. Check device capacity.")
            return data.hex()
    raise ValueError(
        "No driver-backed EEPROM or register window. See hwmon for live sensor values."
    )


def led_test(agent, service, channel, wait=time.sleep):
    data = agent.call("inspect", service=service)
    intensity = f"LED/{channel}/multi_intensity"
    brightness = f"LED/{channel}/brightness"
    if not all(k in data["settings"] for k in (intensity, brightness)):
        raise ValueError("Choose a writable multicolor indicator.")
    original = {k: data["values"][k] for k in (intensity, brightness)}
    current = original.copy()

    def change(key, target):
        req = agent.call("prepare", service=service, field=key, value=target)
        if req["before"] != current[key]:
            agent.call("cancel")
            raise ValueError("Indicator changed during test.")
        current[key] = target
        result = agent.call("apply", token=req["token"], service=service)
        if result["values"][key] != target:
            raise ValueError("LED readback failed.")

    observations = []
    try:
        change(brightness, str(min(16, data["settings"][brightness]["range"][1])))
        for color in ("128 0 0", "0 128 0", "0 0 128"):
            change(intensity, color)
            wait(0.25)
            v = agent.call("inspect", service=service)["values"]
            if v[intensity] != color:
                raise ValueError("Indicator policy changed during test.")
            faults = {
                k: x
                for k, x in v.items()
                if k.startswith(f"LED/{channel}/")
                and k.split("/")[-1]
                in ("fault", "open", "short", "open_fault", "short_fault")
            }
            observations.append([color, faults or "No electrical flags exposed"])
    finally:
        failed = []
        for key in (intensity, brightness):
            try:
                if (
                    agent.call("inspect", service=service)["values"][key]
                    != original[key]
                ):
                    change(key, original[key])
            except (ValueError, OSError, LookupError):
                failed.append(key)
        if failed:
            raise ValueError("Check LED restoration: " + ", ".join(failed))
    return {"readback": observations, "restored": True}


def image(path, identity, offset, capacity):
    from lab_data import firmware

    summary = firmware(path, identity)
    size = path.stat().st_size - 16
    if (
        offset < 0x400000
        or offset % 4096
        or size < 1
        or offset + ((size + 4095) // 4096) * 4096 > capacity
    ):
        raise ValueError("Image exceeds the writable slot.")
    return {
        "file": path.name,
        "bytes": size,
        "start": offset,
        "capacity": capacity,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "image": summary,
    }


def verify(source, reader, offset):
    with source.open("rb") as f:
        f.seek(16)
        while expected := f.read(65536):
            if reader(len(expected), offset) != expected:
                raise ValueError(
                    f"Flash readback mismatch at {offset:#x}. Keep power on and inspect the card."
                )
            offset += len(expected)


def flash_target(agent, pci, identity, name):
    if identity not in OFFSETS or not re.fullmatch(r"[a-zA-Z0-9_-]{1,90}\.bin", name):
        raise ValueError("Unsupported card or image file name.")
    if (pci / "driver").resolve().name != "ptp_ocp":
        raise ValueError("Requires the Linux ptp_ocp driver.")
    base = FIRMWARE.resolve(strict=True)
    path = base / name
    for target in (base, path):
        st = target.lstat()
        if st.st_uid != 0 or st.st_mode & 0o022 or target.is_symlink():
            raise ValueError(
                "Use a root-owned firmware directory and image without group or other write access."
            )
    if not path.is_file():
        raise ValueError("Missing firmware image.")
    devices = [
        p
        for p in (agent.root / "class/mtd").glob("mtd*")
        if re.fullmatch("mtd[0-9]+", p.name) and pci in p.resolve().parents
    ]
    if (
        len(devices) != 1
        or read(devices[0] / "erasesize") != "4096"
        or read(devices[0] / "type") != "nor"
    ):
        raise ValueError(
            "Expected one SPI NOR device with 4 KiB erase size on this card."
        )
    mtd = devices[0]
    spec = image(path, identity, OFFSETS[identity], int(read(mtd / "size") or 0))
    spec.update(mtd=mtd.name, pci=pci.name)
    return path, mtd, spec


def program(pci, path, mtd, spec):
    with os.fdopen(device(mtd, Path("/dev")), "rb", buffering=0) as stream:
        # Only the driver writes flash. Never open MTD for writing.
        result = subprocess.run(
            [
                "/usr/sbin/devlink",
                "dev",
                "flash",
                "pci/" + pci.name,
                "file",
                "time-card-studio/" + path.name,
            ],
            check=False,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
        )
        if result.returncode:
            raise ValueError(
                "Driver flash failed. Inspect before reboot. " + result.stderr[:200]
            )
        verify(path, lambda n, pos: os.pread(stream.fileno(), n, pos), spec["start"])
    return "Driver completed. Full image readback verified."


def operation(agent, op, service, args):
    card, pci = agent.connected(service)
    identity = (read(pci / "vendor"), read(pci / "device"))
    if op == "bus_read":
        return read_bus(agent, pci, **args)
    if op == "oscillator" and identity == ART:
        return art(card)
    if op == "art_eeprom" and identity == ART:
        return art(card, "eeprom", args["size"])
    if not agent.control:
        raise ValueError("Control access is required.")
    if op == "motion" and identity in (("0x18d4", "0x1008"), ("0x2163", "0x1008")):
        from sensor_hub import capture

        return capture(card, pci, agent.root, args["address"])
    if op == "indicator":
        return led_test(agent, service, args["channel"])
    if op == "save_coarse" and identity == ART:
        return art(card, "save_coarse", args["before"])
    if op == "adjust" and identity == ART:
        field = args["field"]
        if field not in BOUNDS or art(card, field) != args["before"]:
            raise ValueError("Read the oscillator again before adjusting.")
        if art(card, field, args["value"]) != args["value"]:
            raise ValueError("Oscillator readback differs.")
        return art(card)
    if op in ("review_flash", "flash"):
        pending = getattr(agent, "flash_plan", None)
        agent.flash_plan = None
        if op == "review_flash":
            _, _, spec = flash_target(agent, pci, identity, args["name"])
            token = secrets.token_hex(24)
            agent.flash_plan = (service, token, spec, time.monotonic() + 120)
            return dict(spec, token=token)
        if (
            not pending
            or pending[:2] != (service, args.get("token"))
            or time.monotonic() > pending[-1]
        ):
            raise ValueError("Review the firmware again.")
        path, mtd, spec = flash_target(agent, pci, identity, pending[2]["file"])
        if spec != pending[2]:
            raise ValueError("Image or hardware changed after review.")
        return program(pci, path, mtd, spec)
    raise ValueError("Operation not supported on this board.")


def rehearse(path, corrupt=False):
    """Simulate the driver erase, program and verify sequence. No device access."""
    spec = image(path, None, 0x400000, 0x4400000)
    base = spec["start"]
    rom = bytearray([255]) * ((spec["bytes"] + 4095) // 4096 * 4096)
    with path.open("rb") as source:
        source.seek(16)
        for pos in range(0, len(rom), 4096):
            chunk = source.read(4096)
            rom[pos : pos + len(chunk)] = chunk
    if corrupt:
        rom[0] ^= 1
    verify(path, lambda n, pos: rom[pos - base : pos - base + n], base)
    return dict(
        spec, simulation="Entire simulated slot verified. No device was accessed."
    )
