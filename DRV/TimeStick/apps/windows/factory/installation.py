import os, json, struct, binascii, datetime
from flash import TIMING, need

def durable(path, body):
    temporary = path.with_name(path.name + '.pending')
    with temporary.open('wb') as f:
        f.write(body); f.flush(); os.fsync(f.fileno())
    os.replace(temporary, path)
    if os.name == "nt": return
    fd = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


class Record:
    def __init__(self, folder):
        self.folder = folder
        folder.mkdir(parents=True, exist_ok=False)
        self.report = dict(state='started', passed=False, flashWrites=0, flashWriteAttempts=0,
                           programmingCompletionUncertain=False, efuseWrites=0,
                           coldPowerCycleVerified=False, productionQualified=False,
                           startedAt=datetime.datetime.now(datetime.timezone.utc).isoformat())
        self.save()

    def save(self):
        durable(self.folder / 'result.json', (json.dumps(self.report, indent=2) + '\n').encode())

    def event(self, name, **details):
        with (self.folder / 'events.jsonl').open('a') as f:
            f.write(json.dumps(dict(event=name, **details)) + '\n'); f.flush(); os.fsync(f.fileno())

    def stage(self, text, percent=None):
        percent = self.report.get("progress", 1) if percent is None else percent
        if self.report['state'] != text or self.report.get('progress') != percent:
            print(json.dumps(dict(state='working', message=text, busy=True, progress=percent)), flush=True)
        self.report['state'] = text
        self.report['progress'] = percent
        self.save()


def verify_installed(d, p, assets, root, image):
    need(d.version() == TIMING, 'Timing firmware 74 is not running.')
    sections = p.inspect_header(image)
    p.inspect_header(image, 4096)
    need(image[sections[0][1]:sections[0][1] + sections[0][2]] == assets['code']
         and image[sections[1][1]:sections[1][1] + sections[1][2]] == assets['data'],
         'Resident recovery is not the supplied 71 image.')
    need(p.inspect_header(image, 4096) == p.FACTORY_SECTIONS, 'Factory fallback differs from the supported layout.')
    records = []
    for a in range(0x50000, 0x52000, 128):
        raw = image[a:a + 128]
        sequence = struct.unpack_from('<Q', raw, 8)[0]
        state, confirmed_slot, trial_slot = raw[16:19]
        confirmed_counter, trial_counter = struct.unpack_from('<II', raw, 20)
        valid_state = (state in (1, 4) and trial_slot == 255 and trial_counter == 0 and raw[60:92] == bytes(32)) or (
            state in (2, 3) and trial_slot in (0, 1) and trial_slot != confirmed_slot
            and trial_counter > confirmed_counter and any(raw[60:92]))
        if (raw[:8] == b'TSTKAB02' and sequence and confirmed_counter and confirmed_slot in (0, 1)
                and any(raw[28:60]) and valid_state and raw[19] == 0 and raw[100:124] == b'\xff' * 24
                and raw[124:] == bytes(4) and struct.unpack_from('<I', raw, 96)[0] == binascii.crc32(raw[:96])):
            need(all(struct.unpack_from('<Q', r, 8)[0] != sequence or r == raw for r in records),
                 'Conflicting boot journal records.')
            records.append(raw)
    need(bool(records), 'No valid confirmed boot record.')
    last = max(records, key=lambda r: struct.unpack_from('<Q', r, 8)[0])
    need(last[16] == 1 and last[17] in (0, 1) and last[18] == 255
         and struct.unpack_from('<I', last, 20)[0] == 22
         and last[28:60].hex() == assets['manifest']['payloadSHA256'], 'Firmware 74 is not the confirmed image.')
    slot = 0x60000 + last[17] * 0x20000
    need(image[slot:slot + 0x18000] == assets['payload']
         and image[slot + 0x18000:slot + 0x18000 + len(assets['auth'])] == assets['auth'], 'Signed application bytes differ.')
    header = image[slot + 0x19000:slot + 0x19100]
    need(header[:8] == b'TSTKUP01' and header[252:] == bytes(4)
         and struct.unpack_from('<I', header, 100)[0] == binascii.crc32(header[:100])
         and struct.unpack_from('<II', header, 72) == (22, len(assets['payload']))
         and header[40:72] == last[28:60], 'Application slot header is invalid.')
    code = assets['timing']
    need(d.memory(0x1000000, len(code)) == code, 'Running executable differs from firmware 74.')
    diagnostic = list(struct.unpack('<12I', d.get(0xed, 0, 0, 48)))
    need(diagnostic[2] == 0, 'Firmware reports a fault.')
    d.same_identity()
    return dict(residentRevision='01027fb0', firmwareRevision=TIMING, confirmedCounter=22,
                confirmedSlot=last[17], identityVerified=True, diagnostic=diagnostic)


def program(d, baseline, target, plan, p, record):
    """Use the generated sectors, with no chip erase or replay after uncertainty."""
    d.rom_guard()
    need(d.read_flash() == baseline, 'Flash changed before programming. Stopped without writing.')
    current = bytearray(baseline)
    for index, step in enumerate(plan['orderedSectorOperations']):
        a = step['offset']; desired = target[a:a + 4096]
        need(p.sha(bytes(current[a:a + 4096])) == step['expectedBeforeSHA256']
             and p.sha(desired) == step['expectedAfterSHA256'], 'Programming plan mismatch.')
        if a in (0, 4096):
            # Prove every staged byte before changing either boot selector.
            need(d.read_flash() == bytes(current), 'Staging readback failed before boot activation.')
            if a == 0:
                p.inspect_header(bytes(current), 4096)
        need(d.read_flash(a, 4096) == bytes(current[a:a + 4096]), 'Sector changed before programming.')
        erased = bytes(current[a:a + 4096]) == b'\xff' * 4096
        need(erased or a in (0, 4096), 'Only empty payload sectors can be installed.')
        record.stage('Installing boot selector...' if a == 0 else 'Installing recovery and firmware...', 20 + 70 * index // len(plan['orderedSectorOperations']))
        d.begin_writes()
        if not erased:
            record.event('erase-intent', address=a)
            record.report['flashWriteAttempts'] += 1
            record.report['programmingCompletionUncertain'] = True; record.save()
            d.erase_sector(a)
            record.report['flashWrites'] += 1
            need(d.read_flash(a, 4096) == b'\xff' * 4096, 'Sector erase could not be verified.')
            record.report['programmingCompletionUncertain'] = False
        for offset in step['programPageOffsets']:
            page = desired[offset:offset + 256]
            if page == b'\xff' * 256:
                continue
            need(d.read_flash(a + offset, 256) == b'\xff' * 256, 'Programming page is not empty.')
            record.event('page-intent', address=a + offset, sha256=p.sha(page))
            record.report['flashWriteAttempts'] += 1
            record.report['programmingCompletionUncertain'] = True; record.save()
            d.program_page(a + offset, page)
            record.report['flashWrites'] += 1
            need(d.read_flash(a + offset, 256) == page, 'Page readback failed. No automatic retry.')
            record.report['programmingCompletionUncertain'] = False
            record.event('page-verified', address=a + offset)
        d.finish_writes()
        need(d.read_flash(a, 4096) == desired, 'Sector readback failed.')
        current[a:a + 4096] = desired
        record.event('sector-verified', address=a)
        record.save()
    need(bytes(current) == target, 'Programming plan did not cover the complete target.')
    record.stage('Verifying complete flash and preserved factory data...', 95)
    final = d.read_flash()
    need(final == target, 'Complete flash readback failed.')
    p.preserved(baseline, final)
    durable(record.folder / 'postflash.bin', final)
