"""Time Card Studio factory setup. No writes during discovery or verification."""
import datetime, json, os, re, struct, sys, uuid
from pathlib import Path
import provision as p
from installation import Record, durable, program, verify_installed
from linux_usb import LocalUSB, inventory, BUS, SERIAL, GUIDE
from flash import need, STOCK, TIMING, ROM, ROM_SHA

ASSETS = Path(getattr(sys, '_MEIPASS', Path(__file__).parent)) / 'firmware'
def emit(value):
    print(json.dumps(value), flush=True)

def prepare_ptm(d, first, speed):
    need(first['configuration']==1 and first['version']==TIMING,
         'USB link calibration requires running Time Stick timing firmware.')
    need(speed>=5000, 'USB link calibration requires SuperSpeed.')
    d.identity=first
    # Standard USB SET_FEATURE(LDM_ENABLE), scoped to this attachment.
    # It neither programs flash nor changes USB configuration.
    need(d.d.ctrl_transfer(0x00,3,53,0,b'',timeout=1000)==0,
         'USB link calibration request failed.')
    d.same_identity()
    return dict(serial=first['serial'],mac=first['mac'],linkCalibrationRequested=True)

def validate_factory_serial(serial, image):
    # Long factory serials must come from a preserved, valid parameter record.
    # A permissive descriptor alone does not establish programming compatibility.
    if len(serial) == 8:
        return
    need(SERIAL.fullmatch(serial), 'Unsupported factory serial.')
    p.validate_factory(image)
    header=image[0x2000:0x200c]
    signature,flags,start,count,_=struct.unpack('<HHIHH',header)
    need(signature==0x5aa5 and p.sum16(header)==65535 and flags&1,
         'Long factory serial requires a verified flash parameter record.')
    found=None
    for offset in range(start,start+count*20,20):
        block=image[offset:offset+20]
        if block[0]&15==0 or block[:4]==b'\xff'*4:
            break
        checksum=sum(block[:4])
        while checksum>255: checksum=(checksum&255)+(checksum>>8)
        while checksum>15: checksum=(checksum&15)+(checksum>>4)
        if checksum==15 and block[0]&15==4:
            found=block[1:19].split(b'\0')[0]
    need(found==serial.encode('ascii'), 'USB serial does not match preserved factory parameters.')

def resume_factory_backup(base, serial, live):
    candidates=sorted(base.glob('*-'+serial+'-*'),reverse=True)
    need(bool(candidates), 'Mask ROM requires this app\'s saved factory installation record.')
    folder=candidates[0]
    report=json.loads((folder/'result.json').read_bytes())
    before=report.get('identityBefore',{})
    need(report.get('state')=='stopped' and report.get('backupSaved') is True
         and report.get('flashWrites')==0 and report.get('flashWriteAttempts')==0
         and report.get('programmingCompletionUncertain') is False
         and before.get('serial')==serial and before.get('mac')==live['mac']
         and before.get('version')==STOCK,
         'Factory recovery record is uncertain or belongs to a different device. No write was retried.')
    paths=[folder/'factory-read1.bin',folder/'factory-read2.bin']
    need(all(path.stat().st_size==0x200000 for path in paths), 'Incomplete factory recovery backup.')
    one,two=(path.read_bytes() for path in paths)
    need(one==two, 'Factory recovery backups differ.')
    validate_factory_serial(serial,one)
    return one,report['targetSHA256'],folder.name

def main(args):
    if args == ['check-assets']:
        a=p.load_assets(ASSETS)
        emit(dict(release=74,counter=a['manifest']['releaseCounter']));return
    base=Path(os.environ.get('XDG_DATA_HOME', str(Path.home()/'.local/share')))/'org.opentimeserver.timecard.stick'/'Factory74'
    base.mkdir(parents=True,exist_ok=True)
    if args == ['devices']:
        try: rows=inventory()
        except (RuntimeError,OSError) as e:
            emit(dict(available=False,devices=[],reason=str(e)));return
        devices=[]
        for d,s,b in rows:
            if not SERIAL.fullmatch(s):
                devices.append(dict(id=s+'@'+b,serial=s,mac='',location=0,version='unidentified',state='unsupported',
                    detail='ASIX USB device detected. This serial format is not qualified for Time Stick programming.'))
                continue
            receipt=base/(s+'.json')
            installed=receipt.exists()
            if installed:
                info=json.loads(receipt.read_bytes());mac=info['mac']
                need(info['serial']==s and re.fullmatch(r'(?:[0-9a-f]{2}:){5}[0-9a-f]{2}',mac),'Invalid installation receipt.')
                devices.append(dict(id='verify:'+s+':'+mac.replace(':',''), serial=s,mac=mac,location=0,version='01027fb5',state='installed',
                                    detail='Verify the booted firmware using USB MIDI.'))
                continue
            shared=d.get('accessible', False)
            devices.append(dict(id=s+'@'+b,serial=s,mac='',location=0,version='01027fb5' if installed else 'unidentified',
                state=('installed' if installed else 'needs-identification') if shared else 'unsupported',
                detail=(f'USB {b}: ready for identification.' if shared else f'USB {b}: enable the raw-usb Snap permission and USB device access. No firmware was changed.')))
        emit(dict(available=True,devices=devices));return
    import fcntl
    lock=(base/'factory.lock').open('a+b')
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    if len(args) == 2 and args[0] in ('startup-check','startup','startup-receipt'):
        import startup
        try:
            emit(startup.run(args[0],args[1],base,inventory,LocalUSB,GUIDE))
        finally:
            lock.close()
        return
    need(len(args)==2 and args[0] in ('install','probe','prepare-ptm'),'Unsupported factory operation.')
    serial,sep,bus=args[1].partition('@')
    need(sep and SERIAL.fullmatch(serial) and BUS.fullmatch(bus),'Invalid selection.')
    assets=p.load_assets(ASSETS)
    d=LocalUSB(serial,bus)
    pending=base/(serial+'.json')
    record=None; cfg=None; restore=False
    try:
        d.open_selected()
        first=d.identify();cfg=first['configuration']
        if args[0]=='prepare-ptm':
            speed=int(Path('/sys/bus/usb/devices',bus,'speed').read_text().strip())
            emit(prepare_ptm(d,first,speed));return
        if cfg==2:
            restore=True
            d.set_configuration(1)
            live=d.identify()
            need(live['serial']==first['serial'] and live['mac']==first['mac'],'NCM and hardware identity differ.')
        else:live=first
        d.identity=live;version=live['version']
        if args[0]=='probe':
            emit(live);return
        need(version in (TIMING,STOCK,ROM),
             'Resident recovery is already installed. Use the signed slot updater in Time Card Studio.' if version=='01027fb0'
             else 'Unsupported starting firmware. No flash writes.')
        if version==STOCK and cfg==0:
            restore=True
            d.set_configuration(1);d.same_identity()
            need(d.version()==STOCK,'Stock firmware changed after configuration.')
        resume=resume_factory_backup(base,serial,live) if version==ROM else None
        record=Record(base/(datetime.datetime.now().strftime('%Y%m%d-%H%M%S')+'-'+serial+'-'+uuid.uuid4().hex[:8]))
        record.report.update(identityBefore=live,serial=serial);record.save();d.event=record.event
        if version==TIMING:
            record.stage('Checking running firmware, flash and confirmed counter...')
            image=d.read_flash()
            proof=verify_installed(d,p,assets,ASSETS,image)
            if pending.exists():
                old=json.loads(pending.read_bytes())
                need(old['mac']==live['mac'] and old['sha']==p.sha(image),'Flash or identity changed since installation.')
            record.report.update(state='complete',progress=100,busy=False,passed=True,bootVerified=True,needsReconnect=False,
                                 verification=proof, message=f'{serial}: running firmware 74 and confirmed counter 22 verified.')
        else:
            need(not pending.exists(),'This stick has a previous installation receipt. Review it before reinstalling.')
            if resume:
                d.set_configuration(0)
                need(p.sha(d.memory(0x1050000,40960))==ROM_SHA, 'Unsupported mask ROM.')
                selector=d.reg(0x1074000)
                need(selector in (0,2), 'Unsupported ROM recovery selector.')
                d.rom_guard(selector)
                if selector==2:d.write_reg(0x1074000,0)
                d.rom_guard()
            record.stage('Reading and comparing two full factory backups...', 5)
            one=d.read_flash();two=d.read_flash();d.same_identity()
            need(one==two,'The factory backup reads differ.')
            if resume:need(one==resume[0], 'Flash changed since the stopped factory handoff. No write was retried.')
            validate_factory_serial(serial,one)
            identity=dict(schemaVersion=1,model='TimeStick3',chip='AX88279A',hardwareRevision='V3',flashBytes=len(one),
                          serial=serial,mac=live['mac'],flashSHA256=p.sha(one),identitySource='live-usb-and-verified-factory-layout',factoryIdentityValid=True)
            target,recovery,transfer=p.compose(one,two,identity,assets)
            if resume:
                need(p.sha(target)==resume[1], 'The prepared recovery target changed.')
                record.report.update(resumedFrom=resume[2])
            durable(record.folder/'factory-read1.bin',one);durable(record.folder/'factory-read2.bin',two)
            plan=p.write_output(record.folder/'prepared',one,identity,assets,target,recovery,transfer)
            record.report.update(backupSaved=True,targetSHA256=p.sha(target));record.save()
            # From this point the guarded programmer owns this configuration until cold boot.
            restore=False
            record.stage('Preparing the selected stick for programming...', 20)
            if version==STOCK:d.enter_rom(one)
            program(d,one,target,plan,p,record)
            durable(pending,json.dumps(dict(serial=serial,mac=live['mac'],sha=p.sha(target))).encode())
            record.report.update(state='awaiting-reconnect',progress=100,busy=False,passed=False,flashVerified=True,
                                 needsReconnect=True,message=f'{serial}: flash verified. Remove USB power for 15 seconds, reconnect, then choose Verify.')
        record.save();emit(record.report)
    except BaseException as e:
        if record:
            record.report.update(state='stopped',busy=False,passed=False,message=str(e),automaticRetry=False);record.save()
        raise
    finally:
        try:
            if restore and d.d is not None:d.set_configuration(cfg)
        finally:d.close();lock.close()
if __name__=='__main__':
    try:main(sys.argv[1:])
    except Exception as exc:
        emit(dict(state='stopped',busy=False,progress=0,passed=False,message=str(exc) or type(exc).__name__));sys.exit(1)
