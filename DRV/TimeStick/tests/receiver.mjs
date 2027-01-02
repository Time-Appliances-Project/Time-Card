import {mkdtemp, readFile, writeFile} from 'node:fs/promises';
import {execFileSync} from 'node:child_process';
import {resolve} from 'node:path';

const tmp=await mkdtemp(resolve('.build/timestick-receiver-review.'));
const review='apps/mobile/modules/timestick-native/review-tests/';
const cases=['MIDI','GNSS','SignedRAM','GM','DualRole','AppServo'].map(name=>review+name+'ReceiverMain.swift');
const modules=['ClockBridge','HostPTM','AppServo','MIDIControl','MIDIJournal','MIDITelemetry','MIDIRunStore',
  'FirmwarePolicy','RAMProtocol','FirmwareProtocol','GNSS','FirmwareCrypto','FactoryImage','SignedRAMPackage','RAMAuthorization'];
// Swift extensions require the same source file to inspect private receiver state.
const files=['Apple/TimeStickMIDIReceiver.swift',...cases];
const fixture='apps/mobile/test/timestick/fixtures/';
const combined=tmp+'/Review.swift';
await writeFile(combined,(await Promise.all(files.map(f=>readFile(f,'utf8')))).join('\n'));
execFileSync('xcrun',['swiftc','-parse-as-library',combined,...modules.map(n=>'Apple/TimeStick'+n+'.swift'),
  '-framework','CoreMIDI','-o',tmp+'/review'],{stdio:'inherit'});
execFileSync(tmp+'/review',['--fresh-export'],{env:{...process.env,CFFIXED_USER_HOME:tmp+'/fresh'},stdio:'inherit'});
execFileSync(tmp+'/review',[fixture+'signed-ram-v1.json',fixture+'golden-gm.json'],
  {env:{...process.env,CFFIXED_USER_HOME:tmp+'/sandbox'},stdio:'inherit'});
