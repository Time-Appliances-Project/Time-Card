import { describe, expect, it } from 'vitest';
import { ioCommand, ioSnapshot, ioStatus, ppsValue } from '../../../../packages/timestick-client/shared-io';
import { checkedSysex, decode, put } from '../../../../packages/timestick-client/wire';
import type { GNSSSnapshot } from '../../../../packages/timestick-client/types';

const mac = Uint8Array.of(0xcc,0x47,0x92,0,2,3), addr = 'cc:47:92:00:02:03';
const idle: GNSSSnapshot = { availability: 'unknown', active: false, supportedBaudRates: [], rxBytes: 0, droppedBytes: 0,
  clientDroppedBytes: 0, overflow: false, sessionID: 'test', chunks: [], mayOwnRX: true };
describe('Windows shared-header commands', () => {
  it('requires acknowledgement before TX and encodes one to four bytes', () => {
    expect(() => ioCommand(5,4,6,mac,9600)).toThrow();
    const start=decode(ioCommand(5,4,6,mac,9600,{operation:'startTX',headerOutputAcknowledged:true}))!;
    expect(start.version).toBe(6); expect(start.raw[11]).toBe(1);
    const write=decode(ioCommand(5,5,7,mac,0,{operation:'write',hex:'AB 00 21 ff'}))!;
    expect([...write.raw.slice(10,16)]).toEqual([4,0,171,0,33,255]);
    expect(() => ioCommand(5,5,7,mac,0,{operation:'write',hex:'123'})).toThrow();
    expect(ppsValue({operation:'pps',mode:'output',connector:'ufl',polarity:1})).toBe(14);
  });
  it('validates status and keeps ownership while PPS alone holds a lease', () => {
    const b=new Uint8Array(80); b[0]=5;b[4]=4;b[8]=5;b[11]=1;b[40]=1;b[77]=7;b[78]=31;
    b.set(mac,32);b[48]=2;b[49]=1;b[50]=1;put(b,28,12);put(b,42,15,2);
    const read=()=>ioStatus(checkedSysex(6,0x41,b),5,4,5,addr);
    expect(ioSnapshot(read()!,idle,addr)).toMatchObject({active:false,mayOwnIO:true,mayOwnRX:true,pps:{mode:'output',connector:'ufl',polarity:1}});
    expect(ioStatus(checkedSysex(6,0x41,b),5,6,5,addr)).toBeNull();
    b[48]=0;put(b,42,0,2);expect(ioSnapshot(read()!,idle,addr).mayOwnIO).toBe(false);
    b[51]=1;expect(read()).toBeNull();
  });
});
