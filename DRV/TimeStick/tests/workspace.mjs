import assert from 'node:assert/strict';
import { chromium } from 'playwright-core';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { readFile } from 'node:fs/promises';

const mobile = '.build/ios/TimeStick';
const mac = '.build/TimeStick';
const forbidden = /contest|leaderboard|scoreboard|servo sprint|request a time stick|timestick-request|sign[- ](in|out)|\/v1\/(auth|events)\//i;
for (const dir of [mobile, mac, 'dist']) {
  const code = await readFile(dir + '/stick.js', 'utf8');
  assert.ok(!forbidden.test(code), dir + ' must not include conference screens or services');
  assert.ok(code.includes('firmwareFetch'), dir + ' must retain native firmware downloads');
  const html = await readFile(dir + '/index.html', 'utf8');
  const expected = dir === 'dist' ? "connect-src 'self' ipc: http://ipc.localhost;" : "connect-src 'none';";
  assert.ok(html.includes(expected), dir + ' must only enable the required local bridge');
}
const tauri = JSON.parse(await readFile('apps/windows/src-tauri/tauri.conf.json', 'utf8'));
assert.ok(tauri.app.security.csp.includes("connect-src 'self' ipc: http://ipc.localhost;"));

const browser = await chromium.launch(process.env.CHROME_PATH
  ? {executablePath:process.env.CHROME_PATH} : {channel:'chrome'});
try {
  for (const platform of ['iphone','ipad','mac','windows','linux']) {
    const width = {iphone:390,ipad:820,mac:1180,windows:1366,linux:1280}[platform];
    const page=await browser.newPage({viewport:{width,height:860}});
    page.setDefaultTimeout(4000);
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.route('https://**',r=>r.abort());
    await page.addInitScript(platform=>{
      window.calls=[];
      if (platform==='windows' || platform==='linux') {
        Object.defineProperty(navigator,'platform',{value:platform==='windows'?'Win32':'Linux x86_64'});
        window.__TAURI_INTERNALS__={invoke:async(_, {method})=>{
          window.calls.push(method);
          if(method==='pulseStatus') return JSON.stringify({active:false,ready:false,scheduled:0,audioPlayedBack:0});
          if(method==='clockNow') return JSON.stringify({now:String(Math.round(performance.now()*1e6))});
          return JSON.stringify(['list','ethernetAdapters','savedRuns','timeNICAdapters'].includes(method)?[]:null);
        }};
      } else {
        window.studioMac=platform==='mac';
        window.webkit={messageHandlers:{timeStick:{postMessage:async({method})=>{
          window.calls.push(method);
          return ({midiStatus:{connected:false,records:[],exchanges:[],frames:0,receiving:false},
            midiSources:[],midiSavedRuns:[],keys:[],factorySetupDevices:{available:false,devices:[]},
            snapshot:{wiredInterfaces:[],interfaces:[]}})[method]??null;
        }}}};
      }
    },platform);
    const ios = platform === 'iphone' || platform === 'ipad';
    const dir = ios ? mobile : platform === 'mac' ? mac : 'dist';
    await page.goto(pathToFileURL(resolve(dir, 'index.html')).href);
    const mark = page.locator('img[src="./TimeStickMark.svg"]');
    await mark.waitFor();
    assert.equal(await mark.getAttribute('alt'), '');
    await mark.evaluate(image => image.decode());
    const bounds = await mark.boundingBox();
    assert.ok(bounds && bounds.width <= 36 && bounds.x > width / 2);
    const label=name=>page.getByText(name,{exact:true}).first();
    const click=name=>label(name).click();
    if(platform==='windows'||platform==='linux') {
      await click('TimeNIC');
      await label('Start PTP').waitFor();
      await click('‹ Back');
    }
    for(const name of ['Dashboard','Runs','Device','Firmware','GNSS serial','PPS settings',
      'Precision clock and pulses']) await click(name);
    await click('Simulation');
    assert.equal(await page.getByText(forbidden).count(), 0);
    await click('Practice in simulation');
    await click('Start simulation');
    await label('Visual Rep. running').waitFor();
    await click('Stop simulation');
    await click('Return to Time Stick');
    await label('Device').waitFor();
    assert.equal(await page.getByText(forbidden).count(), 0);
    const calls=await page.evaluate(()=>window.calls);
    assert.ok(calls.includes('midiSavedRuns')||calls.includes('savedRuns'));
    assert.ok(!calls.some(m=>/install|exchange|flash|community/i.test(m)));
    assert.deepEqual(errors,[]);
    console.log(platform+': passed');
    await page.close();
  }
} finally {await browser.close();}
