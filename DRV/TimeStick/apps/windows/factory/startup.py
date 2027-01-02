"""One-time V3 Ethernet startup provisioning for the desktop USB helper.

No address, package path, URL or flash bytes are accepted from the UI.
The slot updater and resident own both timing slots and the boot journal.
"""
import binascii
import json
import re
import struct
import uuid
from urllib.request import HTTPRedirectHandler, build_opener

import provision as p
from flash import need, ROM, ROM_SHA
from installation import Record, durable

TIMING = 'bde93def7272fb5835b8e7b80901c1af37d8db00aa71a8e38a8150471409caf1'
COMPANION = 'c67fcbba24625daead2620454c69921d1ee79af6e887847a440a0fc0a9ddccbd'
URL = 'https://api.ispcs.app/v1/timestick/firmware/releases/' + TIMING + '/startup'
START, END, SIZE = 0x160000, 0x186000, 99436
BLANK = b'\xff' * 256


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise RuntimeError('Unexpected startup download redirect.')


def validate(bundle):
    need(len(bundle) == SIZE + 20 + END - START and p.sha(bundle) == COMPANION
         and p.sha(bundle[:SIZE]) == TIMING, 'Wrong or damaged Ethernet startup package.')


def download():
    with build_opener(NoRedirect).open(URL, timeout=15) as response:
        need(response.status == 200 and response.url == URL, 'Ethernet startup is unavailable.')
        bundle = response.read(SIZE + 20 + END - START + 1)
    validate(bundle)
    return bundle


def verify_slot(flash, bundle):
    # Refuse even ambiguous records. Do not search backward for a usable slot.
    rows = {}
    for offset in range(0x50000, 0x52000, 128):
        r = flash[offset:offset+128]
        if r == b'\xff' * 128:
            continue
        sequence = int.from_bytes(r[8:16], 'little')
        need(r[:8] == b'TSTKAB02' and sequence and sequence not in rows and
             r[100:] == b'\xff'*24 + bytes(4) and
             binascii.crc32(r[:96]) == int.from_bytes(r[96:100], 'little'), 'Invalid boot journal.')
        rows[sequence] = r
    need(rows, 'Missing boot journal.')
    row = rows[max(rows)]
    need(row[16] == 4 and row[17] in (0, 1) and row[18:20] == b'\xff\0' and
         row[20:28] == struct.pack('<II', 72, 0) and row[60:92] == bytes(32),
         'Enter recovery from the confirmed 80.4 timing release first.')
    start = 0x60000 + row[17]*0x20000
    image = bundle[SIZE-0x18000:SIZE]
    auth = bundle[16:SIZE-0x18000]
    h = flash[start+0x19000:start+0x19100]
    need(flash[start:start+len(image)] == image and row[28:60].hex() == p.sha(image)
         and flash[start+0x18000:start+0x18000+len(auth)] == auth
         and h[:8] == b'TSTKUP01' and h[24:40] == uuid.UUID(json.loads(auth[:-384])['packageId']).bytes
         and h[40:72] == row[28:60] and h[72:80] == struct.pack('<II', 72, len(image))
         and any(h[80:84]) and h[96:100] == struct.pack('<HH', len(auth)-384, 384)
         and h[100:104] == struct.pack('<I', binascii.crc32(h[:100]))
         and h[104:] == b'\xff'*148 + bytes(4), 'Confirmed timing authorization does not match the release.')


def prepare(flash, bundle):
    validate(bundle)
    need(len(flash) == p.FLASH_BYTES and
         p.sha(flash[:4096]) == '6e3968915e66d29ab84cda404a10d79d1d3ed22841414b03357508b074f23ee0'
         and p.sha(flash[4096:8192]) == 'bdf1ddb1850125d3eb63515fcc354c3723d523e3438bce71cfda58e366baf8ea'
         and flash[8192:8204] == bytes(10)+b'\xff\xff', 'Unsupported startup layout.')
    old = p.inspect_header(flash)
    need(old[0][3] == '9852d8929a759c7c580cce27f461759086d897cc77d096d1c0eba5778e6a208b'
         and old[1][3] == 'f40b77d0a035eef91b29db52104bcb1275eedde8f30b375bc3d106a48089cb8e'
         and old[2:] == p.FACTORY_SECTIONS[2:] and p.inspect_header(flash, 4096) == p.FACTORY_SECTIONS,
         'Original recovery or fallback differs.')
    verify_slot(flash, bundle)
    need(flash[START:END] == b'\xff'*(END-START), 'Startup staging already contains data. Do not retry.')
    staged = flash[:START] + bundle[SIZE+20:] + flash[END:]
    target = bundle[SIZE:SIZE+20] + staged[20:]
    need(p.inspect_header(target)[2:] == old[2:] and p.inspect_header(target,4096) == p.FACTORY_SECTIONS,
         'Startup header failed verification.')
    return staged, target


def program(d, original, bundle, record, recheck):
    staged, target = prepare(original, bundle)
    durable(record.folder/'before.bin', original)
    need((record.folder/'before.bin').read_bytes() == original, 'Backup verification failed.')
    record.report.update(baselineSHA256=p.sha(original), targetSHA256=p.sha(target), backupSaved=True)
    record.save()

    def write(address, data, expected):
        # Marker programming only clears bits. Read back the complete page.
        need(address % 256 == 0 and (0 <= address < 4096 or START <= address < END), 'Unsafe page.')
        need(d.read_flash(address, 256) == expected, 'Unexpected page before programming.')
        record.event('page-intent', address=address)
        record.report['flashWriteAttempts'] += 1
        d.program_page(address, data)
        need(d.read_flash(address, 256) == bytes(x & y for x,y in zip(expected, data)), 'Page readback failed.')
        record.report['flashWrites'] += 1

    d.rom_guard()
    need(d.read_flash() == original, 'Flash changed before staging.')
    for base in range(START, END, 4096):
        sector = staged[base:base+4096]
        if sector == b'\xff'*4096:
            continue
        d.rom_guard()
        record.report['programmingCompletionUncertain'] = True
        record.stage('Staging Ethernet and recovery...', 20 + 55*(base-START)//(END-START))
        d.begin_writes()
        for off in range(0, 4096, 256):
            page = sector[off:off+256]
            if page != BLANK:
                write(base+off, page, BLANK)
        d.finish_writes()
        need(d.read_flash(base,4096) == sector, 'Staging verification failed.')
        record.report['programmingCompletionUncertain'] = False
        record.save()

    record.stage('Checking complete staging and release before activation...', 79)
    need(d.read_flash() == staged and recheck() == bundle, 'Staging or publication changed. Original startup retained.')
    d.rom_guard()
    need(d.read_flash(0,8192) == original[:8192], 'Boot headers changed.')
    record.report.update(programmingCompletionUncertain=True, headerAttempted=True)
    record.stage('Activating Ethernet startup. Keep USB connected.', 88)
    d.begin_writes()
    record.event('erase-intent', address=0)
    record.report['flashWriteAttempts'] += 1
    d.erase_sector(0)
    need(d.read_flash(0,4096) == b'\xff'*4096, 'Primary erase failed.')
    record.report['flashWrites'] += 1
    unmarked = target[:36] + b'\xff' + target[37:4096]
    for offset in reversed(range(0,4096,256)):
        write(offset, unmarked[offset:offset+256], BLANK)
    need(d.read_flash(0,8192) == unmarked + original[4096:8192], 'Unmarked header failed verification.')
    write(0, BLANK[:36] + b'\xa5' + BLANK[37:], unmarked[:256])
    d.finish_writes()
    d.rom_guard()
    record.stage('Verifying every byte including both timing slots...', 96)
    need(d.read_flash() == target, 'Final flash readback failed. Do not repeat the installation.')
    record.report.update(programmingCompletionUncertain=False, flashVerified=True, state='awaiting-reconnect',
                         progress=100, busy=False, message='Startup readback verified. Cold boot verification is still required.')
    record.save()


def run(operation, selection, base, inventory, usb, guide):
    need(operation in ('startup-check', 'startup', 'startup-receipt') and
         re.fullmatch('[0-9A-Fa-f]{8}:[0-9a-f]{12}:[0-9a-f]{32}', selection),
         'Invalid startup request.')
    serial, raw, attempt = selection.split(':')
    mac = bytes.fromhex(raw).hex(':')
    folder = base / ('startup-' + serial + '-' + attempt)
    if operation == 'startup-receipt':
        result = json.loads((folder/'result.json').read_bytes())
        need(result.get('attempt') == attempt and result.get('serial') == serial and result.get('mac') == mac and
             result.get('companionSHA256') == COMPANION and result.get('state') == 'awaiting-reconnect' and
             result.get('backupSaved') is True and result.get('flashVerified') is True and
             result.get('programmingCompletionUncertain') is False and
             p.sha((folder/'before.bin').read_bytes()) == result.get('baselineSHA256'),
             'No verified readback for this operation. Check the saved setup report.')
        return result
    rows = [(node,bus) for node,s,bus in inventory() if s == serial]
    need(len(rows) == 1, 'Exactly one matching USB stick must be present.')
    node, bus = rows[0]
    need(node.get('accessible') or (node.get('PersistedGuid') and not node.get('ClientIPAddress')), guide)
    bundle = download()
    result = dict(serial=serial, mac=mac, attempt=attempt, companionSHA256=COMPANION, busy=False, passed=False)
    if operation == 'startup-check':
        return dict(result, state='startup-ready', progress=100, message='Verified the matching startup download.')
    record = Record(folder)
    record.report.update(result)
    d = usb(serial,bus)
    d.event = record.event
    try:
        record.stage('Checking recovery and the selected USB device...', 3)
        d.open_selected()
        d.identity = d.identify()
        need(d.identity['serial'] == serial and d.identity['mac'] == mac and
             d.identity['configuration'] == 1 and d.identity['version'] == '01027fb0',
             'Expected the selected V3 in original recovery.')
        need(d.get(0xeb,0,0,40)[8:12] == d.get(0xed,0,0,128)[16:20] == bytes(4),
             'Recovery reported a device fault.')
        d.same_identity()
        record.stage('Entering the built-in ROM...', 6)
        try:
            d.put(0xec,0x524f,0x4d31)
        except OSError:
            # A USB disconnect can precede the ACK. Observe once, never resend.
            record.event('rom-ack-interrupted')
        d.reconnect(ROM)
        need(d.version() == ROM and p.sha(d.memory(0x1050000,40960)) == ROM_SHA, 'Unsupported ROM.')
        if d.configuration() != 0:
            d.set_configuration(0)
        d.rom_guard(2)
        need(d.get(0x2a,0xfa,1,1) == bytes(1) and not d.reg(0x172300) & 3 and not d.reg(0x17210c),
             'Unexpected ROM DMA state.')
        d.write_reg(0x1074000,0)
        d.rom_guard()
        record.stage('Comparing two full backups before staging...', 10)
        original = d.read_flash()
        need(d.read_flash() == original, 'Flash reads disagree.')
        d.rom_guard()
        program(d, original, bundle, record, download)
        return record.report
    except BaseException as error:
        record.report.update(state='stopped', message=str(error), automaticRetry=False)
        record.save()
        raise
    finally:
        d.close()
