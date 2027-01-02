import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { TimeStickClient } from '../../../../packages/timestick-client/client';
import { NativePort } from '../../../../packages/timestick-client/port';
import { crc32, decode, put, sysex } from '../../../../packages/timestick-client/wire';

const mac='cc:47:92:00:12:34',serial='00001234',owner='11111111-2222-4333-8444-555555555555';
function fixture() {
  const queue:number[][]=[], writes:string[]=[];
  let wrong=false;
  const port=new NativePort(async (method,text) => {
    const a=JSON.parse(text);
    if (method==='open')return JSON.stringify({epoch:'session',name:'Time Stick'});
    if (method==='uuid')return JSON.stringify(owner);
    if (method==='poll')return JSON.stringify({connected:true,chunks:queue.splice(0),overflow:0});
    if (method==='write' || method==='writeIncluded') {
      writes.push(method);const d=decode(Uint8Array.from(a.bytes))!.raw;
      const body=new Uint8Array(d[4]===1?278:1);
      if (d[4]===1) {
        body[2]=2;body[4]=63;put(body,12,98304);put(body,16,256,2);put(body,18,2048,2);body[22]=body[23]=1;
        body.set([204,71,146,0,18,52],32);
        for(const [at,value] of [[38,wrong?'00009999':serial],[70,'TimeStick3'],[86,'AX88279A'],[102,'V3'],[118,'tstk-rv32-app-v2'],[150,'1.0.0-beta.73.1']] as const)body.set(new TextEncoder().encode(value),at);
      } else {
        expect(a.serial).toBe(serial);expect(a.mac).toBe(mac);
      }
      const b=new Uint8Array(36+body.length);b.set(d.slice(0,32));b[5]=1;put(b,6,body.length,2);b.set(body,32);put(b,b.length-4,crc32(b.slice(0,-4)));
      queue.push([...sysex(4,48,b)]);
    }
    return 'null';
  });
  return {client:new TimeStickClient(port),writes,changeIdentity:()=>{wrong=true;}};
}
async function complete<T>(p:Promise<T>) {
  const result=p.then(value=>({value}),error=>({error}));await vi.advanceTimersByTimeAsync(200);
  const r=await result;if('error' in r)throw r.error;return r.value;
}
beforeEach(()=>vi.useFakeTimers());afterEach(()=>vi.useRealTimers());
describe('Linux included firmware command lane',()=>{
  it('keeps generic mutations denied and refreshes device identity before the native gate',async()=>{
    const f=fixture();await f.client.connect(1);
    await expect(f.client.firmwareExchange(0x18,2,owner,'')).rejects.toThrow('qualified');
    expect(await complete(f.client.includedFirmwareExchange(serial,mac,0x18,2,owner,''))).toBe('AA==');
    expect(f.writes).toEqual(['write','writeIncluded']);
    f.changeIdentity();
    await expect(complete(f.client.includedFirmwareExchange(serial,mac,0x18,3,owner,''))).rejects.toThrow('changed');
    expect(f.writes).toEqual(['write','writeIncluded','write']);
    await f.client.disconnect();
  });
});
