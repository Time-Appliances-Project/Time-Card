"""Offline, per-device SPI image preparation for ASIX factory provisioning.

This program never accesses USB, SPI, efuse, or a physical programmer.
"""
import argparse
import binascii
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import uuid

FLASH_BYTES = 0x200000
SECTOR = 4096
RESIDENT_CODE = 0xA0000
RESIDENT_DATA = 0xB4000
SLOT0 = 0x60000
JOURNAL = 0x50000
RESERVED = [(0x50000, 0x52000), (0x60000, 0xA0000), (0xA0000, 0xB5000)]
# Only these bytes may differ from the unit's original flash.
MUTABLE = [(0, 68), (0x1000, 0x1044), (0x50000, 0x50080),
           (0x60000, 0x78000), (0x78000, 0x79000), (0x79000, 0x79100),
           (RESIDENT_CODE, 0xB3000), (RESIDENT_DATA, 0xB5000)]
FACTORY_SECTIONS = [
    ('cpu-code', 0x5000, 66816, 'e33bd90918a39d18cf0504e566a1cb35e84392e780b29f0fb6c993e723962565'),
    ('cpu-data', 0x18000, 2880, '507222759c8e2f572281f899eabc6314f7a06c33a40d89785f25c7b6a4380ff0'),
    ('phy-code', 0x1D000, 131072, 'c0566bdf6c9dade692c2607d3b9500fdf253c5483a7e2365fd50a3787ee09e33'),
    ('phy-data', 0x3D000, 32832, 'a9134daab8ec6f875df46f41be4d9d9a3f449e0c4ea06592fa3f9340dd899538'),
]
FACTORY_SHA = '01b4ae5d44e7158da568bf10e9b7fe785e90afbc56a910052498eeaf4d396dc4'
CHAIN_SHA = '11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7'


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def sum16(data):
    require(len(data) % 2 == 0, 'Odd header checksum size')
    value = sum(struct.unpack('<' + 'H' * (len(data) // 2), data))
    while value >> 16:
        value = (value & 65535) + (value >> 16)
    return value


def inspect_header(flash, offset=0):
    require(len(flash) == FLASH_BYTES and offset in (0, SECTOR), 'Invalid flash size/header')
    h = flash[offset:offset + 68]
    require(h[36:44] == bytes.fromhex('a55a050001090000'), 'Unsupported ROM flags/signature')
    require(sum16(h[:44]) == sum16(h[32:68]) == 65535, 'ROM header checksum mismatch')
    entries = [('cpu-code', *struct.unpack_from('<IIH', h, 0)),
               ('cpu-data', *struct.unpack_from('<IHH', h, 12)),
               ('phy-code', *struct.unpack_from('<IIH', h, 44)),
               ('phy-data', struct.unpack_from('<I', h, 56)[0],
                struct.unpack_from('<H', h, 60)[0], struct.unpack_from('<H', h, 54)[0])]
    sections = []
    for name, start, size, crc in entries:
        require(start >= 0x5000 and size > 0 and start + size <= FLASH_BYTES, 'Invalid ROM section range')
        body = flash[start:start + size]
        require(binascii.crc_hqx(body, 0) == crc, name + ' CRC mismatch')
        sections.append((name, start, size, sha(body)))
    for i, a in enumerate(sections):
        for b in sections[i + 1:]:
            require(a[1] + a[2] <= b[1] or b[1] + b[2] <= a[1], 'ROM sections overlap')
    return sections


def protected_ranges():
    cursor = 0
    for lo, hi in MUTABLE:
        if cursor < lo:
            yield cursor, lo
        cursor = hi
    if cursor < FLASH_BYTES:
        yield cursor, FLASH_BYTES


def preserved(before, after):
    require(len(before) == len(after) == FLASH_BYTES, 'Full 2MiB images required')
    for lo, hi in protected_ranges():
        require(before[lo:hi] == after[lo:hi], 'Protected bytes changed at ' + hex(lo))


def record_identity(record, baseline):
    require(isinstance(record, dict), 'Identity record must be an object')
    require(record.get('schemaVersion') == 1, 'Unsupported identity record schema')
    require(record.get('model') == 'TimeStick3' and record.get('chip') == 'AX88279A'
            and record.get('hardwareRevision') == 'V3' and record.get('flashBytes') == FLASH_BYTES,
            'Unsupported hardware identity')
    serial, mac = record.get('serial', ''), record.get('mac', '')
    require(isinstance(serial, str) and re.fullmatch(r'[A-Za-z0-9._-]{1,31}', serial)
            and serial not in ('.', '..'), 'Invalid live serial')
    require(isinstance(mac, str) and re.fullmatch(r'[0-9a-f]{2}(?::[0-9a-f]{2}){5}', mac), 'Invalid live MAC')
    raw = bytes.fromhex(mac.replace(':', ''))
    require(any(raw) and not (raw[0] & 1), 'MAC must be nonzero and unicast')
    require(record.get('flashSHA256') == sha(baseline), 'Identity record is not bound to these flash reads')
    require(record.get('identitySource') in ('live-device-and-manufacturing-record', 'live-usb-and-verified-factory-layout'), 'Live manufacturing identity required')
    require(record.get('factoryIdentityValid') is True, 'Factory identity has not been validated')
    return serial, mac


def validate_factory(baseline):
    require(inspect_header(baseline) == FACTORY_SECTIONS, 'Unsupported factory CPU/PHY image or layout')
    # Reserved/security header words must match the supported unsigned ROM mode.
    require(baseline[20:36] == bytes(16) and baseline[64:68] == bytes(4),
            'Unsupported ROM security/header extension')
    secondary = baseline[0x1000:0x1044]
    require(secondary in (bytes(68), b'\xff' * 68, baseline[:68]), 'Unrecognized secondary header')
    for lo, hi in RESERVED:
        require(baseline[lo:hi] == b'\xff' * (hi - lo), 'Provisioning reservation occupied at ' + hex(lo))
    h = baseline[0x2000:0x200c]
    if h not in (bytes(10) + b'\xff\xff', bytes(12), b'\xff' * 12):
        signature, flags, start, count, _ = struct.unpack('<HHIHH', h)
        require(signature == 0x5AA5 and sum16(h) == 65535, 'Invalid factory parameter header')
        require(flags & ~3 == 0, 'Unsupported factory parameter header flags')
        if flags & 1:
            require(0 < count <= 256 and start >= 0x200c and start + count * 20 <= FLASH_BYTES,
                    'Invalid factory parameter allocation')
            end = start + count * 20
            # Include erase sectors, not just byte-change ranges.
            forbidden = [(0, 0x2000), *RESERVED]
            require(all(end <= lo or hi <= start for lo, hi in forbidden), 'Factory parameters overlap provisioning sectors')
            require(all(end <= s or s + n <= start for _, s, n, _ in FACTORY_SECTIONS), 'Parameters overlap executable sections')
    return inspect_header(baseline)


def load_assets(bundle):
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import padding
    pins = {
        'TimeStick-V3-74.tspkg': '2a6e5dba81c211a687714f440207da7e5cbf2de0b05fae94f5768f04466ab6e7',
        'persistent-public.der': 'd78d4d386280e26081c21780bf06f796cd2e82c56a0024d6bfe006646dcd4aa5',
        'resident71-code.bin': '2a5b38df803ac5346af1e07a1f648656115ad7819a0bd16070c093835bc52191',
        'resident71-data.bin': '06d369a68d56ef8dfe7cec6c9c542180b3739365a22e1bb150d93163111da11d',
        'timing74-code.bin': 'b9ec0aefd2c73e34e895068b5c3d0563d3abf3daaa82ac8516c357f616cc8d02'}
    files = {name: (bundle / name).read_bytes() for name in pins}
    require(all(sha(files[k]) == v for k, v in pins.items()), 'Included firmware integrity check failed.')
    pkg = files['TimeStick-V3-74.tspkg']
    ml, sl, reserved = struct.unpack_from('<IHH', pkg, 8)
    require(pkg[:8] == b'TSTKFW01' and 0 < ml <= 2048 and sl == 384 and reserved == 0
            and len(pkg) == 16 + ml + sl + 0x18000, 'Invalid firmware package')
    mb = pkg[16:16+ml]; sig = pkg[16+ml:16+ml+sl]; payload = pkg[16+ml+sl:]
    key = serialization.load_der_public_key(files['persistent-public.der'])
    key.verify(sig, b'TimeStick firmware package v1\n' + mb, padding.PSS(mgf=padding.MGF1(hashes.SHA256()), salt_length=32), hashes.SHA256())
    m = json.loads(mb)
    require([m.get(k) for k in ('releaseCounter','imageVersion','model','chip','hardwareRevision','imageABI','payloadSHA256')] ==
            [22,'1.0.0-beta.74','TimeStick3','AX88279A','V3','tstk-rv32-app-v2',sha(payload)], 'Unexpected release identity.')
    require(payload[:8] == b'TSTKAPP2' and payload[28:32].hex() == '01027fb5', 'Invalid executable revision.')
    def padded(data): return data + b'\xff' * (-len(data) % 64)
    return dict(manifest=m, manifestLength=ml, auth=mb+sig, payload=payload, code=padded(files['resident71-code.bin']),
                data=padded(files['resident71-data.bin']), timing=files['timing74-code.bin'])

def compose(first, second, identity, assets):
    require(len(first) == FLASH_BYTES and first == second, 'Two identical full flash reads are required')
    serial, mac = record_identity(identity, first)
    factory = validate_factory(first)
    m = assets['manifest'];payload = assets['payload'];auth = assets['auth']
    code, data = assets['code'], assets['data']
    require(len(code) <= 0x13000 and len(data) <= 0x1000, 'Resident exceeds reservation')
    require(len(auth) <= 0x1000, 'Authentication exceeds slot reservation')
    target = bytearray(first)
    target[SLOT0:SLOT0 + len(payload)] = payload
    target[0x78000:0x78000 + len(auth)] = auth
    transfer = uuid.uuid5(uuid.UUID(m['packageId']), sha(first) + ':' + serial + ':' + mac).bytes
    header = bytearray(b'\xff' * 256);header[:8] = b'TSTKUP01';header[8:24] = transfer
    header[24:40] = uuid.UUID(m['packageId']).bytes;header[40:72] = bytes.fromhex(m['payloadSHA256'])
    struct.pack_into('<III', header, 72, m['releaseCounter'], len(payload), 1)
    header[84:96] = bytes(12);struct.pack_into('<HH', header, 96, assets['manifestLength'], 384)
    struct.pack_into('<I', header, 100, binascii.crc32(header[:100]));header[252:256] = bytes(4)
    target[0x79000:0x79100] = header
    journal = bytearray(b'\xff' * 128);journal[:8] = b'TSTKAB02';struct.pack_into('<Q', journal, 8, 1)
    journal[16:20] = bytes([1, 0, 255, 0]);struct.pack_into('<II', journal, 20, m['releaseCounter'], 0)
    journal[28:60] = bytes.fromhex(m['payloadSHA256']);journal[60:92] = bytes(32)
    struct.pack_into('<I', journal, 92, 1);struct.pack_into('<I', journal, 96, binascii.crc32(journal[:96]))
    journal[124:128] = bytes(4);target[JOURNAL:JOURNAL + 128] = journal
    target[RESIDENT_CODE:RESIDENT_CODE + len(code)] = code
    target[RESIDENT_DATA:RESIDENT_DATA + len(data)] = data
    target[0x1000:0x1044] = first[:68]  # This same unit's factory header.
    primary = bytearray(first[:68])
    struct.pack_into('<IIH', primary, 0, RESIDENT_CODE, len(code), binascii.crc_hqx(code, 0))
    struct.pack_into('<IHH', primary, 12, RESIDENT_DATA, len(data), binascii.crc_hqx(data, 0))
    struct.pack_into('<H', primary, 10, 0);struct.pack_into('<H', primary, 10, sum16(primary[:44]) ^ 65535)
    target[:68] = primary
    require(target[20:68] == first[20:68], 'PHY/security header changed')
    preserved(first, target)
    require(inspect_header(target)[2:] == factory[2:], 'PHY header changed')
    require(inspect_header(target, SECTOR) == factory, 'Factory fallback mismatch')
    recovery = bytearray(target);recovery[:68] = first[:68]
    require(inspect_header(recovery) == factory, 'Factory selection restoration invalid')
    return bytes(target), bytes(recovery), transfer.hex()


def write_output(output, baseline, identity, assets, target, recovery, transfer):
    require(not output.exists(), 'Output exists; select a fresh per-device directory')
    output.mkdir(parents=True)
    (output / 'sectors').mkdir()
    files = {'original.bin': baseline, 'provisioned.bin': target, 'factory-selection-restore.bin': recovery}
    for name, body in files.items():
        (output / name).write_bytes(body)
    (output / 'identity-before.json').write_text(json.dumps(identity, indent=2) + '\n')
    steps = []
    offsets = [a for a in range(0, FLASH_BYTES, SECTOR) if baseline[a:a + SECTOR] != target[a:a + SECTOR]]
    offsets.sort(key=lambda a: (2 if a == 0 else 1 if a == SECTOR else 0, a))
    for order, a in enumerate(offsets, 1):
        name = f'sectors/{a:06x}.bin';body = target[a:a + SECTOR];(output / name).write_bytes(body)
        pages = list(range(256, SECTOR, 256)) + [0] if a in (0, SECTOR) else list(range(0, SECTOR, 256))
        steps.append(dict(order=order, offset=a, bytes=SECTOR, file=name,
                          stage='activate-primary-last' if a == 0 else 'factory-fallback' if a == SECTOR else 'stage-payload-and-metadata',
                          expectedBeforeSHA256=sha(baseline[a:a + SECTOR]), expectedAfterSHA256=sha(body),
                          eraseBytes=SECTOR, programPageBytes=256, programPageOffsets=pages,
                          requireReadbackBeforeNextStep=True))
    report = dict(schemaVersion=1, serial=identity['serial'], mac=identity['mac'], model='TimeStick3', chip='AX88279A',
                  hardwareRevision='V3', residentRevision='01027fb0', firmwareRevision='01027fb5', releaseCounter=22,
                  confirmedSlot=0, initialJournalSequence=1, transferId=transfer,
                  baselineSHA256=sha(baseline), targetSHA256=sha(target), factoryRestoreSHA256=sha(recovery),
                  sourcePackageSHA256='2a6e5dba81c211a687714f440207da7e5cbf2de0b05fae94f5768f04466ab6e7',
                  recoveryChainSHA256=CHAIN_SHA, protectedBytesPreserved=True,
                  identityValuesAreExternalLiveAssertions=True, flashImageCannotProveEfuseIdentity=True,
                  efuseWrites=0, hardwareCommandsIssued=0, programmingBackendIncluded=False,
                  productionQualified=False, factoryAcceptancePending=True,
                  allWritesRequireSameLiveSerialMACAndBaseline=True, chipErasePermitted=False,
                  protectedRanges=[dict(start=lo, endExclusive=hi, sha256=sha(baseline[lo:hi])) for lo, hi in protected_ranges()],
                  orderedSectorOperations=steps)
    (output / 'program-plan.json').write_text(json.dumps(report, indent=2) + '\n')
    (output / 'SHA256SUMS.txt').write_text(''.join(sha(p.read_bytes()) + '  ' + p.relative_to(output).as_posix() + '\n'
                                               for p in sorted(output.rglob('*')) if p.is_file()))
    return report
