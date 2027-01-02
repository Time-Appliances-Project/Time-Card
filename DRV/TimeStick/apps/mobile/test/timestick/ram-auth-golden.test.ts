import { constants, createHash, createPublicKey, verify } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import golden from './fixtures/signed-ram-v1.json';
import { ramFirmwareTrust, validateSignedRAMPackage } from '../../../../packages/timestick-firmware/ram-package';
import { decodeRAMAuth, ramAuthPacket, RAMAuthorizationSession } from '../../../../packages/timestick-client/ram-auth';
import { crc32, decode, hex, put, sysex, uint } from '../../../../packages/timestick-client/wire';

describe('actual C firmware golden vectors', () => {
  it('agrees with all request/response frames, signature, derived manifest and TVA2 owner floor', async () => {
    const fromHex = (value: string) => new Uint8Array(Buffer.from(value, 'hex'));
    const publicKey = createPublicKey({ key: Buffer.from(golden.publicDER, 'hex'), format: 'der', type: 'spki' });
    const trust = ramFirmwareTrust(async b => new Uint8Array(createHash('sha256').update(b).digest()), new Map([['test-key', {
      algorithm: 'rsa-pss-sha256-3072', signatureBytes: 384,
      verify: async (message, signature) => verify('sha256', message, { key: publicKey, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }, signature),
    }]]));
    const manifest = new TextEncoder().encode(golden.manifest), payload = fromHex(golden.payload), signature = fromHex(golden.signature), bytes = new Uint8Array(16 + manifest.length + signature.length + payload.length);
    bytes.set(new TextEncoder().encode('TSTKRM01')); put(bytes, 8, manifest.length); put(bytes, 12, 384, 2); bytes.set(manifest, 16); bytes.set(signature, 16 + manifest.length); bytes.set(payload, 16 + manifest.length + 384);
    const pkg = await validateSignedRAMPackage(bytes, trust);
    for (const frame of golden.frames) for (const key of ['request', 'response'] as const) {
      const raw = fromHex(frame[key]), wire = sysex(6, 0x41, raw), p = decodeRAMAuth(wire, key === 'response'); expect(p).not.toBeNull();
      expect(ramAuthPacket(p!.operation, p!.request, p!.owner, p!.body, key === 'response')).toEqual(wire);
    }
    const first = decodeRAMAuth(sysex(6, 0x41, fromHex(golden.frames[0].request)), false)!, owner = first.owner;
    let at = 0;
    const result = await new RAMAuthorizationSession({ owner, now: () => 1000, cancelled: () => false, exchange: async wire => {
      const q = decodeRAMAuth(wire, false)!;
      if (q.operation === 1) {
        const info = decodeRAMAuth(sysex(6, 0x41, fromHex(golden.frames[0].response)))!.body; info[4] = 0; put(info, 8, 10000);
        return ramAuthPacket(1, q.request, owner, info, true);
      }
      // Golden C exchange starts with CLAIM. The host's preceding QUERY advances IDs once.
      const frame = golden.frames[at++], expected = fromHex(frame.request); put(expected, 8, uint(expected, 8) + 1); put(expected, expected.length - 4, crc32(expected.slice(0, -4)));
      expect(decode(wire)!.raw).toEqual(expected);
      const reply = fromHex(frame.response); put(reply, 8, uint(reply, 8) + 1); put(reply, reply.length - 4, crc32(reply.slice(0, -4))); return sysex(6, 0x41, reply);
    } }).authorize(pkg, '1.1.1');
    expect(at).toBe(golden.frames.length);
    const args = fromHex(golden.TVA2); expect(uint(args, 124)).toBe(crc32(args.slice(0, 124)));
    expect(hex(args.slice(24, 40))).toBe(owner.replaceAll('-', '')); expect(uint(args, 40) + 1).toBe(result.lastRequestID);
    expect(result.transferManifest).toEqual(Uint8Array.from([...args.slice(44, 50), ...args.slice(52, 100)]));
  });
});
