"""USB transport for the inspected AX88279A stock/ROM path. No retry of writes."""
import ctypes.util
import hashlib
from pathlib import Path
import re
import struct
import sys
import time

ROM_SHA = '88a8aa037da6a9ce8478ab31010659d8f0b02f0592081a09a644dfec887e7b7e'
STOCK, ROM, TIMING = '010209a0', '01010300', '01027fb5'
RCR, MSR, PATH = 0x1071008, 0x1071020, 0x10710b4


def need(ok, message):
    if not ok:
        raise RuntimeError(message)


class USB:
    def get(self, q, v, i, n):
        data = bytes(self.d.ctrl_transfer(0xc0, q, v, i, n, timeout=1500))
        need(len(data) == n, 'Incomplete USB read; stopped.')
        return data

    def put(self, q, v=0, i=0, data=b'', timeout=3000):
        self.event('usb-write-intent', request=q, value=v, index=i, bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
        transferred = self.d.ctrl_transfer(0x40, q, v, i, data, timeout=timeout)
        need(transferred == len(data), 'Incomplete USB write; do not repeat it.')
        self.event('usb-write-ack', request=q, value=v, index=i)

    def configuration(self):
        raw = bytes(self.d.ctrl_transfer(0x80, 8, 0, 0, 1, timeout=1500))
        need(len(raw) == 1, 'USB configuration unavailable.')
        return raw[0]

    def set_configuration(self, value):
        need(value in (0, 1, 2), 'Unsupported USB configuration.')
        self.event('configuration-intent', value=value)
        need(self.d.ctrl_transfer(0, 9, value, 0, b'', timeout=1500) == 0, 'Configuration change failed.')
        need(self.configuration() == value, 'Configuration readback failed.')

    def version(self):
        return b''.join(self.get(0x2a, a, 1, 1) for a in (0xfd, 0xfe, 0xff, 0xfc)).hex()

    def memory(self, address, count):
        return b''.join(self.get(0x11, p & 65535, p >> 16, min(256, address + count - p))
                        for p in range(address, address + count, 256))

    def reg(self, address):
        return int.from_bytes(self.memory(address, 4), 'little')

    def write_reg(self, address, value):
        need(address in (RCR, PATH, 0x1074000), 'Register write outside installer scope.')
        self.put(0x11, address & 65535, address >> 16, struct.pack('<I', value))
        need(self.reg(address) == value, 'Register write readback failed.')

    def same_identity(self):
        need(self.d.serial_number == self.identity['serial']
             and self.get(1, 0x10, 6, 6).hex() == self.identity['mac'].replace(':', ''),
             'Device identity changed; stopped.')

    def spi_idle(self):
        value = self.reg(0x1072010)
        need(value not in (0xdeadbeef, 0xffffffff) and not value & 3, 'SPI DMA is busy or unavailable.')

    def read_flash(self, address=0, count=0x200000):
        need(address >= 0 and count > 0 and address + count <= 0x200000 and address % 256 == count % 256 == 0,
             'Invalid flash read range.')
        data = []
        version = self.version()
        need(version in (STOCK, ROM, TIMING), 'Unsupported flash-read firmware.')
        # Timing71 services FLASH_READ itself and rejects direct SPI-register
        # reads. Its maintenance guard serializes these read-only requests.
        # Raw stock/ROM accesses retain the explicit SPI idle checks.
        guarded = version != TIMING
        for a in range(address, address + count, 256):
            if guarded:
                self.spi_idle()
            data.append(self.get(0x21, a >> 16, a & 65535, 256))
            if guarded:
                self.spi_idle()
        return b''.join(data)

    def rom_guard(self, selector=0):
        self.same_identity()
        need(self.configuration() == 0 and self.version() == ROM, 'Device is not in the supported ROM.')
        need(self.reg(0x10c0000) & 3 == 0 and self.reg(0x1074000) == selector, 'ROM context changed.')
        need(not self.memory(0x1042520, 4)[1] & 0x34 and self.reg(0xf0018) == 0, 'ROM policy/MD32 mismatch.')
        need(not self.reg(0x10c8100) & 0x02020000, 'BFM remains active.')
        need(all(self.reg(a) == 0 for a in (0x10c8104, 0x10c8108, 0x172390, 0x133810)), 'DMA remains active.')
        need(self.reg(0x172100) & 0x1000001 == 0x1000000 and self.reg(0x172200) == 0x1000000,
             'USB DMA remains active.')
        self.spi_idle()

    def stock_guard(self, selector=0):
        self.same_identity()
        need(self.configuration() == 0 and self.version() == STOCK, 'Stock context changed.')
        need(self.reg(0x10c0000) == 7 and self.memory(0x1040120, 4) == bytes(4), 'Stock policy mismatch.')
        need(self.reg(0x1074000) == selector and self.reg(0xcfa1c) & 0x1f0 == 0x10, 'Stock clock/selector mismatch.')
        need(self.reg(0x10c8100) == 0xf and all(self.reg(a) == 0 for a in (0x10c8104, 0x10c8108, 0x172390, 0x133810)),
             'Stock DMA remains active.')
        need(self.reg(0x172100) == self.reg(0x172200) == 0x1000000 and self.reg(0x1072010) == 8, 'Stock DMA is not idle.')

    def enter_rom(self, baseline):
        original_configuration = self.configuration()
        need(self.version() == STOCK and original_configuration in (1, 2), 'A fresh supported factory stick is required.')
        transferred = False
        saved = None
        mac_touched = False
        selector_attempted = False
        configured = False
        try:
            configured = True
            self.set_configuration(0)
            self.stock_guard()
            code = self.memory(0x1000000, 66816)
            expected = baseline[0x5000:0x15500]
            need(code[:0x10350] == expected[:0x10350] and code[0x104fc:] == expected[0x104fc:],
                 'Factory executable differs from the inspected version.')
            need(hashlib.sha256(self.memory(0x1050000, 40960)).hexdigest() == ROM_SHA, 'Unsupported mask ROM.')
            saved = {a: self.reg(a) for a in (RCR, MSR, PATH)}
            need(all(v not in (0xdeadbeef, 0xffffffff) for v in saved.values())
                 and not saved[RCR] & 0x80000000 and not saved[MSR] & 0x1000000, 'MAC is not stopped.')
            self.stock_guard(); mac_touched = True; self.write_reg(PATH, saved[PATH] & ~0x3000000)
            self.stock_guard(); self.write_reg(RCR, saved[RCR] | 0x80000000)
            need(self.reg(MSR) == saved[MSR] and self.reg(0x120000) not in (0xdeadbeef, 0xffffffff), 'PTP state unavailable.')
            self.stock_guard(); self.put(0xe3, 1)
            samples = []
            for _ in range(3):
                sample = [self.reg(a) for a in (0x120000, 0x120010, 0x120024)]
                need(all(v not in (0xdeadbeef, 0xffffffff) for v in sample) and not sample[0] & 0x4f, 'PTP DMA remains active.')
                samples.append(sample); time.sleep(.02)
            need(all(s[1:] == samples[0][1:] for s in samples), 'PTP DMA heads are moving.')
            self.stock_guard()
            selector_attempted = True
            self.write_reg(0x1074000, 2)
            self.stock_guard(2)
            transferred = True
            self.event('rom-entry-attempt')
            try:
                self.put(0xe2, timeout=2000)
            except OSError as error:
                self.event('rom-entry-observe-only', error=str(error))
            self.reconnect(ROM)
            self.rom_guard(2)
            need(hashlib.sha256(self.memory(0x1050000, 40960)).hexdigest() == ROM_SHA, 'Mask ROM changed after entry.')
            self.write_reg(0x1074000, 0)
            self.rom_guard()
        finally:
            if configured and not transferred and self.d is not None:
                # Restore only while still in the same stock execution context.
                self.stock_guard(2 if selector_attempted and self.reg(0x1074000) == 2 else 0)
                if mac_touched:
                    self.write_reg(RCR, saved[RCR])
                    need(self.reg(MSR) == saved[MSR], 'MAC cleanup could not be verified.')
                    self.write_reg(PATH, saved[PATH])
                if selector_attempted:
                    self.write_reg(0x1074000, 0)
                self.set_configuration(original_configuration)

    def status(self, allowed=0):
        self.spi_idle()
        value = int.from_bytes(self.get(0x2c, 0, 0, 4), 'little')
        self.spi_idle()
        need(not value & ~allowed, 'Flash status/protection differs from the supported state.')
        return value

    def ready(self, seconds):
        end = time.monotonic() + seconds
        while self.status(3) & 1:
            need(time.monotonic() < end, 'Flash completion is uncertain. Stopped without retry.')
            time.sleep(.003)

    def flash_command(self, request, address=0, data=b'', timeout=3000):
        need(request in (0x22, 0x23, 0x24, 0x28), 'Unsupported flash command.')
        self.rom_guard()
        self.put(request, address >> 16, address & 65535, data, timeout)

    def begin_writes(self):
        self.status(); self.flash_command(0x22)
        need(self.status(2) == 2, 'Flash write-enable was not established.')

    def finish_writes(self):
        self.flash_command(0x23); self.ready(1); self.status()

    def erase_sector(self, address):
        need(address in (0, 4096), 'Only boot-header sectors may be erased during fresh installation.')
        self.flash_command(0x28, address, timeout=5000); self.ready(5)

    def program_page(self, address, data):
        need(address % 256 == 0 and len(data) == 256, 'Invalid programming page.')
        self.status(2); self.flash_command(0x24, address, data); self.ready(1)
