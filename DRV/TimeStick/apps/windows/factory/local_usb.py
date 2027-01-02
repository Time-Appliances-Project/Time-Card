"""Exclusive endpoint-zero session to one explicitly shared, local TimeStick."""
import json, os, re, socket, struct, subprocess, time
from pathlib import Path
from flash import USB, STOCK, TIMING, ROM, need

ID = re.compile(r'USB\\VID_0B95&PID_1790\\([0-9A-Fa-f]{8})', re.I)
BUS = re.compile(r'[1-9][0-9]{0,3}-[1-9][0-9]{0,3}')
DEVICE = struct.Struct('!256s32sIIIHHHBBBBBB')
GUIDE = 'Factory setup requires usbipd-win 5 or later. Share only the selected Time Stick as described in Windows factory setup.'

def inventory():
    tool = Path(os.environ['ProgramFiles']) / 'usbipd-win' / 'usbipd.exe'
    need(tool.is_file(), GUIDE)
    result = subprocess.run([str(tool), 'state'], capture_output=True, timeout=8, check=True,
                            creationflags=subprocess.CREATE_NO_WINDOW)
    return [(d, m[1], d['BusId']) for d in json.loads(result.stdout)['Devices']
            if (m := ID.fullmatch(d.get('InstanceId') or '')) and BUS.fullmatch(d.get('BusId') or '')]

def available(serial, bus):
    match = [(d,s,b) for d,s,b in inventory() if s == serial]
    need(len(match) == 1 and match[0][2] == bus, 'The selected USB device or port changed.')
    info = match[0][0]
    need(info.get('PersistedGuid') and not info.get('ClientIPAddress'), 'This stick must be shared locally and idle.')
    return info

class Link:
    def __init__(self, serial, bus):
        available(serial, bus)
        self.s = socket.create_connection(('127.0.0.1',3240), 5)
        self.s.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
        try:
            self.s.sendall(struct.pack('!HHI32s',0x111,0x8003,0,bus.encode()))
            need(struct.unpack('!HHI',self.read(8))==(0x111,3,0),'Windows refused exclusive USB access.')
            path, loc, bn, dn, _, vid, pid, rev, *_ = DEVICE.unpack(self.read(DEVICE.size))
            need(loc.rstrip(b'\0') == bus.encode() and path.rstrip(b'\0').decode().upper()==('USB\\VID_0B95&PID_1790\\'+serial).upper()
                 and (vid,pid,rev)==(0xb95,0x1790,0x500) and 0 < bn <= 65535 and 0 < dn <= 65535, 'Imported device identity changed.')
            self.devid = bn << 16 | dn; self.seq = 0
            desc = self.descriptor(1,0,18)
            need(len(desc)==18 and desc[:2]==bytes([18,1]) and struct.unpack_from('<HHH',desc,8)==(vid,pid,rev),
                 'Device descriptor mismatch.')
            self.serial_number=self.string(desc[16]); need(self.serial_number==serial and self.string(desc[15])=='AX88279A','Physical USB identity differs.')
        except BaseException:
            self.s.close(); raise
    def read(self,n):
        data=bytearray()
        while len(data)<n:
            part=self.s.recv(n-len(data))
            if not part: raise ConnectionError('USB session ended.')
            data.extend(part)
        return bytes(data)
    def ctrl_transfer(self, bm, op, value, index, data, timeout=1500):
        incoming=int(bool(bm&128)); length=data if incoming else len(data)
        need(isinstance(length,int) and 0<=length<=4096,'Invalid control length.')
        self.seq+=1; self.s.settimeout(timeout/1000)
        header=struct.pack('!IIIIIiiiii',1,self.seq,self.devid,incoming,0,0,length,0,-1,0)
        setup=struct.pack('<BBHHH',bm,op,value,index,length)
        self.s.sendall(header+setup+(b'' if incoming else data))
        cmd,seq,dev,direction,ep,status,n,_,packets,errors=struct.unpack('!IIIIIiiiii',self.read(40));self.read(8)
        need((cmd,seq,dev,direction,ep)==(3,self.seq,0,0,0) and packets in (-1,0) and 0<=n<=length,'Invalid USB completion.')
        result=self.read(n) if incoming else n
        if status or errors: raise OSError(f'USB request {op:#x} failed ({status}, {errors}).')
        return result
    def descriptor(self,typ,index,size,lang=0):
        return self.ctrl_transfer(0x80,6,typ<<8|index,lang,size)
    def string(self,index):
        need(index>0,'Missing identity descriptor.')
        b=self.descriptor(3,index,255,0x409)
        need(len(b)>=4 and b[0]==len(b) and b[1]==3,'Invalid identity descriptor.')
        return b[2:].decode('utf-16-le')

class LocalUSB(USB):
    def __init__(self, serial,bus):
        self.serial=serial;self.bus=bus;self.d=None;self.event=lambda *a,**k:None
    def close(self):
        if self.d: self.d.s.close();self.d=None
    def open_selected(self):
        self.close();self.d=Link(self.serial,self.bus)
    def descriptor_mac(self):
        h=self.d.descriptor(2,1,9)
        need(len(h)==9 and h[:2]==b'\x09\x02' and h[5]==2,'Unexpected Ethernet configuration.')
        size=int.from_bytes(h[2:4],'little');need(9<=size<=4096,'Invalid descriptor size.')
        raw=self.d.descriptor(2,1,size);need(len(raw)==size,'Truncated Ethernet descriptor.')
        pos=0; indices=[];ncm=False
        while pos<len(raw):
            n=raw[pos];need(2<=n<=len(raw)-pos,'Malformed USB descriptors.')
            d=raw[pos:pos+n];pos+=n
            if d[1]==4:ncm=n>=9 and d[5:7]==bytes([2,13])
            if ncm and n==13 and d[1:3]==bytes([0x24,15]):indices.append(d[3])
        need(len(indices)==1,'Missing unique NCM MAC address.')
        s=self.d.string(indices[0]);need(re.fullmatch('[0-9a-fA-F]{12}',s),'Malformed NCM MAC.')
        return bytes.fromhex(s)
    def identify(self):
        cfg=self.configuration()
        mac=self.descriptor_mac() if cfg==2 else self.get(1,0x10,6,6)
        need(any(mac) and not mac[0]&1,'Invalid MAC.')
        return dict(serial=self.d.serial_number, mac=mac.hex(':'), configuration=cfg, version='unidentified' if cfg==2 else self.version())
    def reconnect(self,version,seconds=30):
        # A firmware handoff can retain the original USB connection. Releasing
        # an active redirect would reset a device that has already entered ROM.
        try:
            if self.version()==version:
                self.same_identity();return dict(self.identity,version=version)
        except (OSError,RuntimeError):pass
        self.close(); deadline=time.monotonic()+seconds
        while time.monotonic()<deadline:
            try:
                self.open_selected()
                info=self.identify()
                if info['version']==version and info['mac']==self.identity['mac']:return info
            except (OSError,RuntimeError,subprocess.SubprocessError): pass
            self.close();time.sleep(.4)
        raise RuntimeError('ROM did not reappear on the selected port with the same serial and MAC. No write was retried.')
