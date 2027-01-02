/** The OS adapter owns USB endpoints, lifecycle shutdown and bounded native queues. */
export type NativeInvoke = (method: string, argument: string) => Promise<string>;
export class NativePort {
  constructor(readonly invoke: NativeInvoke) {}
  async call<T>(method: string, args: Record<string, unknown> = {}): Promise<T> {
    return JSON.parse(await this.invoke(method, JSON.stringify(args))) as T;
  }
}
const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
export function base64(bytes: Uint8Array) {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const n = bytes[i] * 65536 + (bytes[i + 1] ?? 0) * 256 + (bytes[i + 2] ?? 0);
    out += alphabet[n >>> 18] + alphabet[(n >>> 12) & 63] + (i + 1 < bytes.length ? alphabet[(n >>> 6) & 63] : '=') + (i + 2 < bytes.length ? alphabet[n & 63] : '=');
  }
  return out;
}
export function unbase64(value: string, maximum = 120_000) {
  if (typeof value !== 'string' || value.length > Math.ceil(maximum / 3) * 4 || !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value)) throw new Error('Invalid bounded base64 data.');
  const bytes: number[] = [];
  for (let i = 0; i < value.length; i += 4) {
    const n = alphabet.indexOf(value[i]) * 262144 + alphabet.indexOf(value[i + 1]) * 4096 + Math.max(0, alphabet.indexOf(value[i + 2])) * 64 + Math.max(0, alphabet.indexOf(value[i + 3]));
    bytes.push(n >>> 16); if (value[i + 2] !== '=') bytes.push((n >>> 8) & 255); if (value[i + 3] !== '=') bytes.push(n & 255);
  }
  const out = Uint8Array.from(bytes);
  if (out.length > maximum || base64(out) !== value) throw new Error('Noncanonical base64 data.');
  return out;
}
