"""Per-device Linux libusb transport for the existing guarded factory installer."""
import os
from pathlib import Path
import re
import time
import usb.core
import usb.util
from flash import USB, need, ROM

BUS = re.compile(r'[1-9][0-9]{0,3}-[1-9][0-9]{0,3}(?:\.[1-9][0-9]{0,3}){0,6}')
SERIAL = re.compile(r'(?:[0-9A-Fa-f]{8}|[0-9A-Fa-f]{14})')
GUIDE = 'Enable raw-usb for Time Card Studio and grant the signed-in desktop user access to the selected Time Stick.'

def inventory(root=Path('/sys/bus/usb/devices')):
    rows = []
    for path in sorted(root.glob('*')):
        if not BUS.fullmatch(path.name):
            continue
        def read(name):
            return (path/name).read_text().strip()
        try:
            if (read('idVendor'), read('idProduct'), read('bcdDevice')) != ('0b95', '1790', '0500'):
                continue
            serial = read('serial')
            if not re.fullmatch('[0-9A-Fa-f]{8,32}', serial):
                continue
            bn, dn = int(read('busnum')), int(read('devnum'))
            node = Path(f'/dev/bus/usb/{bn:03}/{dn:03}')
            rows.append((dict(bus=bn,address=dn,path=str(path),accessible=os.access(node, os.R_OK|os.W_OK)),serial,path.name))
        except (FileNotFoundError, PermissionError, ValueError):
            continue
    return rows

class LocalUSB(USB):
    def __init__(self, serial, bus):
        self.serial, self.bus, self.d = serial, bus, None
        self.event = lambda *args, **kw: None
        self.detached = []

    def open_selected(self):
        self.close()
        need(SERIAL.fullmatch(self.serial),
             'This ASIX serial format is not qualified for Time Stick programming. No firmware was changed.')
        rows = [(r,s,b) for r,s,b in inventory() if s == self.serial]
        need(len(rows) == 1 and rows[0][2] == self.bus, 'Selected USB identity or port changed.')
        row = rows[0][0]
        need(row['accessible'], GUIDE)
        self.d = usb.core.find(idVendor=0x0b95,idProduct=0x1790,bus=row['bus'],address=row['address'])
        need(self.d is not None and self.d.bcdDevice == 0x500 and self.d.serial_number == self.serial,
             'The selected USB device identity changed.')

    def close(self):
        if self.d is not None:
            for interface in self.detached:
                try: self.d.attach_kernel_driver(interface)
                except usb.core.USBError: pass
            usb.util.dispose_resources(self.d)
            self.d = None
        self.detached = []

    def set_configuration(self, value):
        need(value in (0,1,2), 'Unsupported USB configuration.')
        self.event('configuration-intent',value=value)
        if self.configuration() != value:
            try:
                configuration = self.d.get_active_configuration()
                interfaces = sorted({i.bInterfaceNumber for i in configuration})
            except usb.core.USBError:
                interfaces = []
            # Never take down a configured network path used by this computer.
            path = Path('/sys/bus/usb/devices')/self.bus
            for net in path.glob('*/net/*'):
                # Linux returns EINVAL for carrier on an administratively down
                # interface. Check IFF_UP first; missing or unreadable flags fail.
                up = int((net/'flags').read_text().strip(), 16) & 1
                if up and (net/'carrier').read_text().strip() == '1':
                    raise RuntimeError('Disconnect Ethernet before factory programming this stick; its network link is active.')
            for interface in interfaces:
                if self.d.is_kernel_driver_active(interface):
                    self.d.detach_kernel_driver(interface)
                    self.detached.append(interface)
            self.d.set_configuration(value)
        need(self.configuration() == value, 'Configuration readback failed.')

    def descriptor_mac(self):
        configs = [c for c in self.d if c.bConfigurationValue == 2]
        need(len(configs) == 1, 'Missing factory Ethernet configuration.')
        indices = []
        for interface in configs[0]:
            if (interface.bInterfaceClass,interface.bInterfaceSubClass) != (2,13): continue
            extra = bytes(interface.extra_descriptors)
            offset = 0
            while offset < len(extra):
                n = extra[offset]
                need(2 <= n <= len(extra)-offset, 'Invalid class descriptor.')
                desc = extra[offset:offset+n];offset += n
                if n == 13 and desc[1:3] == bytes([0x24,15]): indices.append(desc[3])
        need(len(indices) == 1, 'Missing unique NCM MAC descriptor.')
        mac = usb.util.get_string(self.d, indices[0])
        need(re.fullmatch('[0-9A-Fa-f]{12}',mac or ''), 'Malformed factory MAC.')
        return bytes.fromhex(mac)

    def identify(self):
        cfg = self.configuration()
        mac = self.descriptor_mac() if cfg == 2 else self.get(1,0x10,6,6)
        need(any(mac) and not mac[0]&1, 'Invalid device MAC.')
        return dict(serial=self.d.serial_number,mac=mac.hex(':'),configuration=cfg,
                    version='unidentified' if cfg == 2 else self.version())

    def reconnect(self, version, seconds=30):
        def ready(info):
            if info['version'] != version or info['mac'] != self.identity['mac']:
                return False
            self.same_identity()
            if version == ROM:
                # Linux selects a default configuration after re-enumeration.
                # The guarded ROM programmer requires an unconfigured device.
                self.set_configuration(0)
                need(self.version() == ROM, 'ROM changed after configuration.')
                self.same_identity()
            return True
        try:
            if self.version() == version:
                self.same_identity()
                info = dict(self.identity,version=version)
                if ready(info): return info
        except (OSError,RuntimeError): pass
        self.close()
        until = time.monotonic()+seconds
        while time.monotonic()<until:
            try:
                self.open_selected()
                info = self.identify()
                if ready(info): return info
            except (OSError,RuntimeError): pass
            self.close();time.sleep(.4)
        raise RuntimeError('The same stick did not reappear in recovery on its original port. No write was retried.')
