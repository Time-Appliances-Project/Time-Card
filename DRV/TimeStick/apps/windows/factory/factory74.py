"""Time Card Studio factory setup. No writes during discovery or verification."""
import datetime, json, os, re, sys, uuid
from pathlib import Path
import provision as p
from installation import Record, durable, program, verify_installed
from local_usb import LocalUSB, inventory, BUS, GUIDE
from flash import need, STOCK, TIMING

ASSETS = Path(getattr(sys, '_MEIPASS', Path(__file__).parent)) / 'firmware'
def emit(value):
    print(json.dumps(value), flush=True)

def main(args):
    if args == ['check-assets']:
        a=p.load_assets(ASSETS)
        emit(dict(release=74,counter=a['manifest']['releaseCounter']));return
    base=Path(os.environ['LOCALAPPDATA'])/'TimeCardStudio'/'Factory74'
    base.mkdir(parents=True,exist_ok=True)
    if args == ['devices']:
        try: rows=inventory()
        except (RuntimeError,OSError) as e:
            emit(dict(available=False,devices=[],reason=str(e)));return
        devices=[]
        for d,s,b in rows:
            receipt=base/(s+'.json')
            installed=receipt.exists()
            if installed:
                info=json.loads(receipt.read_bytes());mac=info['mac']
                need(info['serial']==s and re.fullmatch(r'(?:[0-9a-f]{2}:){5}[0-9a-f]{2}',mac),'Invalid installation receipt.')
                devices.append(dict(id='verify:'+s+':'+mac.replace(':',''), serial=s,mac=mac,location=0,version='01027fb5',state='installed',
                                    detail='Verify the booted firmware using Windows MIDI.'))
                continue
            shared=bool(d.get('PersistedGuid') and not d.get('ClientIPAddress'))
            devices.append(dict(id=s+'@'+b,serial=s,mac='',location=0,version='01027fb5' if installed else 'unidentified',
                state=('installed' if installed else 'needs-identification') if shared else 'unsupported',
                detail=(f'USB {b}: ready for identification.' if shared else f'USB {b}: disconnect other clients and share only this unit with usbipd bind --busid {b}.')))
        emit(dict(available=True,devices=devices));return
    import msvcrt
    lock=(base/'factory.lock').open('a+b')
    lock.seek(0);msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
    if len(args) == 2 and args[0] in ('startup-check','startup','startup-receipt'):
        import startup
        try:
            emit(startup.run(args[0],args[1],base,inventory,LocalUSB,GUIDE))
        finally:
            lock.close()
        return
    need(len(args)==2 and args[0] in ('install','probe'),'Unsupported factory operation.')
    serial,sep,bus=args[1].partition('@')
    need(sep and re.fullmatch('[0-9A-Fa-f]{8}',serial) and BUS.fullmatch(bus),'Invalid selection.')
    assets=p.load_assets(ASSETS)
    d=LocalUSB(serial,bus)
    pending=base/(serial+'.json')
    record=None; cfg=None; restore=False
    try:
        d.open_selected()
        first=d.identify();cfg=first['configuration']
        if cfg==2:
            restore=True
            d.set_configuration(1)
            live=d.identify()
            need(live['serial']==first['serial'] and live['mac']==first['mac'],'NCM and hardware identity differ.')
        else:live=first
        d.identity=live;version=live['version']
        if args[0]=='probe':
            emit(live);return
        need(version in (TIMING,STOCK),
             'Resident recovery is already installed. Use the signed slot updater in Time Card Studio on Mac.' if version=='01027fb0'
             else 'Unsupported starting firmware. No flash writes.')
        if version==STOCK and cfg==0:
            restore=True
            d.set_configuration(1);d.same_identity()
            need(d.version()==STOCK,'Stock firmware changed after configuration.')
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
            record.stage('Reading and comparing two full factory backups...', 5)
            one=d.read_flash();two=d.read_flash();d.same_identity()
            need(one==two,'The factory backup reads differ.')
            identity=dict(schemaVersion=1,model='TimeStick3',chip='AX88279A',hardwareRevision='V3',flashBytes=len(one),
                          serial=serial,mac=live['mac'],flashSHA256=p.sha(one),identitySource='live-usb-and-verified-factory-layout',factoryIdentityValid=True)
            target,recovery,transfer=p.compose(one,two,identity,assets)
            durable(record.folder/'factory-read1.bin',one);durable(record.folder/'factory-read2.bin',two)
            plan=p.write_output(record.folder/'prepared',one,identity,assets,target,recovery,transfer)
            record.report.update(backupSaved=True,targetSHA256=p.sha(target));record.save()
            # From this point the guarded programmer owns this configuration until cold boot.
            restore=False
            record.stage('Preparing the selected stick for programming...', 20)
            d.enter_rom(one);program(d,one,target,plan,p,record)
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
