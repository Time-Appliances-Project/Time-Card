#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""Check the PCI matches inside a signed Mac App Store package after export."""
import datetime
import hashlib
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

TEAM = "TWFK4FAG36"
HOST = "org.opentimeserver.timecard.macos"
DRIVER = HOST + ".driver"
PCI = "com.apple.developer.driverkit.transport.pci"
KEY = "IOPCIPrimaryMatch"
CARDS = {
    0x04001D9B: "Meta",
    0x100818D4: "Celestica",
    0xA0001AD7: "Orolia/Safran ART",
    0x0400AD5A: "ADVA",
    0x0410AD5A: "ADVA X1",
    0x0420AD5A: "ADVA X2",
    0x10082163: "WiWi Rev 02",
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def parse_entries(entries, allow_masks):
    require(isinstance(entries, list) and entries, "missing PCI permissions")
    matches = []
    for entry in entries:
        require(isinstance(entry, dict) and set(entry) == {KEY},
                "unexpected PCI match constraints, inspect manually")
        raw = entry[KEY]
        require(isinstance(raw, str) and raw.strip(), "invalid primary match list")
        for token in raw.split():
            require(re.fullmatch(r"0[xX][0-9a-fA-F]{1,8}(&0[xX][0-9a-fA-F]{1,8})?", token),
                    "unsupported PCI match syntax")
            value, sep, mask = token.partition("&")
            require(not sep or allow_masks, "driver must request exact PCI IDs")
            matches.append((int(value, 16), int(mask, 16) if sep else 0xffffffff))
    return matches


def covered(value, grants):
    return any((value & mask) == (allowed & mask) for allowed, mask in grants)


def run(*cmd):
    return subprocess.check_output(cmd, stderr=subprocess.PIPE)


def read_entitlements(path):
    return plistlib.loads(run("codesign", "-d", "--entitlements", "-", "--xml", path))


def require_meta_grant(signed, profile):
    # Store processing compares the literal entitlement. The personality above
    # and the device check in TimeCardRegisters.h restrict binding to 1D9B:0400.
    require(signed == profile == [{KEY: "0x00001d9b&0x0000FFFF"}],
            "expected the exact Apple-issued Meta transport entitlement")


def check_package(pkg, cards=CARDS):
    print("Package SHA-256", hashlib.sha256(pkg.read_bytes()).hexdigest())
    with tempfile.TemporaryDirectory() as directory:
        target = Path(directory) / "expanded"
        signature = run("pkgutil", "--check-signature", pkg).decode()
        require("3rd Party Mac Developer Installer:" in signature and
                "(" + TEAM + ")" in signature, "unexpected installer identity")
        run("pkgutil", "--expand-full", pkg, target)
        app, = target.glob("*.pkg/Payload/*.app")
        dext, = (app / "Contents/Library/SystemExtensions").glob("*.dext")
        run("codesign", "--verify", "--deep", "--strict", app)
        run("codesign", "--verify", "--strict", dext)
        host = read_entitlements(app)
        require(host.get("com.apple.security.app-sandbox") and
                host.get("com.apple.developer.system-extension.install") and
                host.get("com.apple.developer.driverkit.userclient-access") == [DRIVER],
                "unexpected host permissions")
        info = plistlib.loads((dext / "Info.plist").read_bytes())
        signed = read_entitlements(dext)
        profile = plistlib.loads(run("security", "cms", "-D", "-i", dext / "embedded.provisionprofile"))
        grant = profile["Entitlements"]
        print("Apple profile", profile["Name"])
        print("Profile expiry (UTC)", profile["ExpirationDate"].isoformat())
        require(profile["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
                "expired profile")
        require(profile["TeamIdentifier"] == [TEAM] and "ProvisionedDevices" not in profile
                and not profile.get("ProvisionsAllDevices"), "expected a Store distribution profile")
        for ent in (grant, signed):
            require(ent.get("com.apple.developer.driverkit") is True and
                    ent.get("com.apple.application-identifier") == TEAM + "." + DRIVER and
                    not ent.get("get-task-allow") and not ent.get("com.apple.security.get-task-allow"),
                    "missing DriverKit, wrong driver ID or debug permission")
        personalities = list(info["IOKitPersonalities"].values())
        require(len(personalities) == 1, "unexpected number of matching personalities")
        values = parse_entries([{KEY: personalities[0][KEY]}], False)
        require(len(values) == len(cards) and set(v for v, _ in values) == set(cards),
                f"driver must match all {len(cards)} exact PCI IDs for this release")
        if set(cards) == {0x04001D9B}:
            require_meta_grant(signed.get(PCI), grant.get(PCI))
            print("PASS signature exactly matches the approved Meta vendor entitlement")
        else:
            values = parse_entries(signed.get(PCI), False)
            require(len(values) == len(cards) and set(v for v, _ in values) == set(cards),
                    f"driver must list all {len(cards)} exact PCI IDs for this release")
        print(f"PASS package signatures, host access, driver identity and {len(cards)} exact device matches")
        grants = parse_entries(grant.get(PCI), True)
        print("Profile IOPCIPrimaryMatch", " ".join(entry[KEY] for entry in grant[PCI]))
        missing = []
        for value, name in cards.items():
            ok = covered(value, grants)
            print(f"{'COVERED' if ok else 'MISSING':7} {value & 0xffff:04x}:{value >> 16:04x}  0x{value:08x}  {name}")
            if not ok:
                missing.append(name)
        require(not missing, "profile does not cover " + ", ".join(missing))
        print(f"PASS Apple PCI coverage for all {len(cards)} signed hardware matches")


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] != "--meta-only"):
        sys.exit("Usage: python3 Tests/StorePCIPermissions.py package.pkg [--meta-only]")
    try:
        check_package(Path(sys.argv[1]).resolve(), {0x04001D9B: "Meta"} if len(sys.argv) == 3 else CARDS)
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as exc:
        print("BLOCKED", exc)
        sys.exit(1)
