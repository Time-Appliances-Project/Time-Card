import { grandmasterTelemetry } from '../../../packages/timestick-client/gm-wire';
import { NativePort } from '../../../packages/timestick-client/port';
import { checkedRaw, crc32, decode, hex, mac, MIDIFramer, telemetry, timingCommand, timingReply, uint } from '../../../packages/timestick-client/wire';

type Connection = { close(): void; online(): boolean };
export type MidiInput = { name: string; open(receive: (bytes: Uint8Array) => void): Promise<Connection> };
export type MidiOutput = { open(): Promise<Connection & { send(bytes: Uint8Array): void }> };
export type MidiDevices = () => { inputs: MidiInput[]; outputs: MidiOutput[] };

export const isTimeStick = (name: string) => /time[ _-]*stick|\bax88279a?\b/i.test(name);
export const wait = (ms: number) => new Promise<void>(resolve => setTimeout(resolve, ms));
export async function waitFor<T>(read: () => T | undefined, timeout: number) {
  const deadline = performance.now() + timeout;
  do {
    const value = read();
    if (value !== undefined) return value;
    await wait(25);
  } while (performance.now() < deadline);
  return undefined;
}

type Session = {
  epoch: string;
  input: Connection;
  output: Awaited<ReturnType<MidiOutput['open']>>;
  mac: string;
  queue: number[][];
  size: number;
  overflow: number;
  guard: Uint8Array[];
};

export class MidiPort {
  private inputs: MidiInput[] = [];
  private session?: Session;
  private opening = false;
  readonly port = new NativePort(async (method, json) => JSON.stringify(await this.invoke(method, JSON.parse(json))));

  constructor(private readonly devices: MidiDevices, private readonly allowPPSOutput = false) {}

  close() {
    const session = this.session;
    if (!session) return;
    this.session = undefined;
    try {
      for (const frame of session.guard) session.output.send(frame);
    } catch {
      // The device's lease expires independently if the host goes away.
    } finally {
      try { session.input.close(); } finally { session.output.close(); }
    }
  }

  private async open(id: number) {
    if (this.session || this.opening) throw new Error('Close the current connection before selecting a stick.');
    const chosen = this.inputs[id - 1];
    if (!chosen) throw new Error('Select a Time Stick from the latest device list.');
    this.opening = true;
    let input: Connection | undefined;
    try {
      const framer = new MIDIFramer();
      let identity: { mac: string; frame: Uint8Array } | undefined;
      let conflict = false;
      let reply: ReturnType<typeof timingReply> = null;
      input = await chosen.open(bytes => {
        const session = this.session;
        if (session) {
          if (session.overflow) return;
          if (session.queue.length === 256 || session.size + bytes.length > 65536) { session.overflow++; return; }
          session.size += bytes.length;
          session.queue.push(Array.from(bytes));
          return;
        }
        for (const frame of framer.feed(bytes)) {
          const address = telemetry(frame)?.record.mac ?? grandmasterTelemetry(frame)?.mac;
          if (address && identity && address !== identity.mac) conflict = true;
          if (address && !conflict) identity = { mac: address, frame };
          const candidate = timingReply(frame);
          if (candidate) reply = candidate;
        }
      });
      const observed = await waitFor(() => conflict ? null : identity, 4500);
      if (!observed) throw new Error(conflict ? 'Multiple devices share this MIDI input.' : 'No timing telemetry from this stick. Check its USB connection and timing firmware.');
      const address = Uint8Array.from(observed.mac.split(':').map(byte => parseInt(byte, 16)));
      const nonce = crypto.getRandomValues(new Uint32Array(1))[0] || 1;
      let sequence = 0;
      for (const candidate of this.devices().outputs) {
        let output: Session['output'] | undefined;
        try {
          output = await candidate.open();
          sequence++;
          output.send(timingCommand(nonce, sequence, 1, address));
          const match = await waitFor(() => {
            if (conflict || !input?.online() || !output?.online()) return false;
            return reply?.nonce === nonce && reply.mac === observed.mac && reply.control.operation === 1 &&
              reply.control.sequence === sequence ? true : undefined;
          }, 1050);
          if (!match) continue;
          const epoch = crypto.randomUUID(), initial = Array.from((identity ?? observed).frame);
          this.session = { epoch, input, output, mac: observed.mac, queue: [initial], size: initial.length, overflow: 0, guard: [] };
          return { epoch, name: `${chosen.name} · ${observed.mac}` };
        } catch {
          // Another program may be using an output. Only a matched reply can authorize commands.
        } finally {
          if (output && this.session?.output !== output) output.close();
        }
      }
      throw new Error('Could not verify the MIDI output for this stick. Close other Time Stick apps and reconnect.');
    } finally {
      if (input && !this.session) input.close();
      this.opening = false;
    }
  }

  private timingFrame(value: number[], session: Session, guard = false) {
    const wire = Uint8Array.from(value);
    const raw = checkedRaw(wire, 3, 0x20, 22) ?? checkedRaw(wire, 3, 0x20, 30);
    const address = raw && Array.from(raw.slice(16, 22), byte => byte.toString(16).padStart(2, '0')).join(':');
    if (!raw || address !== session.mac || ![1, 2, 3, 4, 5, 6, 7, 11].includes(raw[8]) ||
        raw[9] === 4 || (guard && raw[8] !== 3)) throw new Error('Invalid command for the connected Time Stick.');
    return wire;
  }

  private deviceFrame(value: number[], session: Session, guard = false) {
    const wire = Uint8Array.from(value);
    const shared = checkedRaw(wire, 6, 0x40, 22);
    const legacy = !shared && checkedRaw(wire, 5, 0x40, 22);
    const io = shared || legacy;
    if (!io) return this.timingFrame(value, session, guard);

    const operation = io[8], setting = uint(io, 12);
    const address = mac(io.slice(16, 22));
    const direction = setting & 3;
    const validPPS = setting === 0 || (setting <= 15 && (direction === 1 || (direction === 2 && this.allowPPSOutput)));
    const validOperation = legacy ? operation === 1 && setting === 0
      : ((operation === 1 || operation === 3) && setting === 0) ||
        (operation === 4 && setting > 0) ||
        (operation === 5 && validPPS);
    if (address !== session.mac || !uint(io, 0) || !uint(io, 4) || uint(io, 4) === 0xffffffff ||
        io[9] !== 1 || io[10] || io[11] || !validOperation || (guard && operation !== 3)) {
      throw new Error('Invalid PPS command for the connected Time Stick.');
    }
    return wire;
  }

  private async invoke(method: string, args: { id: number; epoch: string; bytes: number[]; frames: number[][] }): Promise<unknown> {
    if (method === 'sources') {
      this.inputs = this.devices().inputs;
      return this.inputs.map((input, index) => ({ id: index + 1, name: input.name }));
    }
    if (method === 'open') return this.open(args.id);
    if (method === 'uuid') return crypto.randomUUID();
    if (method === 'saveRun') return null;
    const session = this.session;
    if (method === 'close') {
      if (session?.epoch === args.epoch) this.close();
      return null;
    }
    if (!session || session.epoch !== args.epoch) throw new Error('The MIDI connection is closed.');
    switch (method) {
      case 'pulse': return null;
      case 'poll': {
        const chunks = session.queue;
        session.queue = [];
        session.size = 0;
        return { chunks, connected: session.input.online() && session.output.online(), overflow: session.overflow };
      }
      case 'guard':
        session.guard = args.frames.map(frame => this.deviceFrame(frame, session, true));
        return null;
      case 'write': {
        const wire = Uint8Array.from(args.bytes);
        const packet = decode(wire);
        // The only firmware request supported here is an empty read-only identity query.
        const readIdentity = packet?.version === 4 && packet.kind === 0x30 && packet.raw.length === 36 &&
          hex(packet.raw.slice(0, 8)) === '5455503101000000' && uint(packet.raw, 32) === crc32(packet.raw.slice(0, 32));
        session.output.send(readIdentity ? wire : this.deviceFrame(args.bytes, session));
        return null;
      }
      default: throw new Error(`Unsupported Time Stick command: ${method}.`);
    }
  }
}
