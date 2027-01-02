import Foundation
import CryptoKit
import Security

/// Release verification is separate from USB transport. Package-supplied keys are never trusted.
struct TimeStickFirmwareCrypto {
    static let algorithm = "rsa-pss-sha256-3072"
    static let domain = Data("TimeStick firmware package v1\n".utf8)
    static let maximumMessageBytes = domain.count + 16 * 1024
    static let maximumHashBytes = 4 * 1024 * 1024 + 17 * 1024

    // Trust the same public key as the installed resident. Signature verification
    // does not grant USB write access; signed-update admission is device scoped.
    private static let releaseKeys: [String: Data] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("TimeStick/FactoryFirmware"),
              let key = try? Data(contentsOf: root.appendingPathComponent("persistent-public.der")),
              SHA256.hash(data: key).map({ String(format: "%02x", $0) }).joined() == "d78d4d386280e26081c21780bf06f796cd2e82c56a0024d6bfe006646dcd4aa5" else { return [:] }
        return ["timestick-persistent-2026-01": key]
    }()
    private let keys: [String: Data]

    init() { keys = Self.releaseKeys }
    init(reviewKeys: [String: Data]) { keys = reviewKeys }

    func trustedKeys() -> [[String: Any]] {
        keys.keys.sorted().compactMap { id in
            guard let encoded = keys[id], Self.publicKey(encoded) != nil else { return nil }
            return ["keyId": id, "algorithm": Self.algorithm, "signatureBytes": 384]
        }
    }

    func verify(keyId: String, algorithm: String, messageBase64: String, signatureBase64: String) -> Bool {
        guard algorithm == Self.algorithm, let encoded = keys[keyId],
              let message = Self.decode(messageBase64, limit: Self.maximumMessageBytes),
              message.count > Self.domain.count, message.starts(with: Self.domain),
              let signature = Self.decode(signatureBase64, limit: 384), signature.count == 384,
              let key = Self.publicKey(encoded),
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePSSSHA256) else { return false }
        return SecKeyVerifySignature(key, .rsaSignatureMessagePSSSHA256,
                                     message as CFData, signature as CFData, nil)
    }

    func sha256(bytesBase64: String) throws -> String {
        guard let data = Self.decode(bytesBase64, limit: Self.maximumHashBytes) else {
            throw NSError(domain: "TimeStickFirmware", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Firmware data is malformed or exceeds the size limit."])
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func decode(_ value: String, limit: Int) -> Data? {
        guard value.utf8.count <= ((limit + 2) / 3) * 4,
              let data = Data(base64Encoded: value), data.count <= limit,
              data.base64EncodedString() == value else { return nil }
        return data
    }

    private static func publicKey(_ encoded: Data) -> SecKey? {
        guard let normalized = normalizedPublicKey(encoded),
              let key = SecKeyCreateWithData(normalized as CFData,
                  [kSecAttrKeyType: kSecAttrKeyTypeRSA,
                   kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              (attributes[kSecAttrKeySizeInBits as String] as? NSNumber)?.intValue == 3072 else { return nil }
        return key
    }

    /// Accept strict PKCS#1 or SPKI, with the same modulus and exponent policy as the device.
    static func normalizedPublicKey(_ encoded: Data) -> Data? {
        guard encoded.count <= 1024 else { return nil }
        var top = DER(bytes: Array(encoded))
        guard let outer = top.take(0x30), top.done else { return nil }
        let pkcs1: [UInt8]
        if outer.first == 0x02 {
            pkcs1 = Array(encoded)
        } else {
            var spki = DER(bytes: outer)
            let rsaEncryption: [UInt8] = [0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01,0x05,0x00]
            guard spki.take(0x30) == rsaEncryption, let bits = spki.take(0x03),
                  bits.first == 0, spki.done else { return nil }
            pkcs1 = Array(bits.dropFirst())
        }
        var wrapper = DER(bytes: pkcs1)
        guard let body = wrapper.take(0x30), wrapper.done else { return nil }
        var rsa = DER(bytes: body)
        guard let modulus = rsa.take(0x02), modulus.count == 385, modulus[0] == 0,
              modulus[1] & 0x80 != 0, rsa.take(0x02) == [1,0,1], rsa.done else { return nil }
        return Data(pkcs1)
    }

    private struct DER {
        let bytes: [UInt8]
        var index = 0
        var done: Bool { index == bytes.count }
        mutating func take(_ tag: UInt8) -> [UInt8]? {
            guard index + 2 <= bytes.count, bytes[index] == tag else { return nil }
            index += 1
            let first = Int(bytes[index]); index += 1
            var length = first
            if first & 0x80 != 0 {
                let count = first & 0x7f
                guard (1...2).contains(count), index + count <= bytes.count, bytes[index] != 0 else { return nil }
                length = 0
                for _ in 0..<count { length = length * 256 + Int(bytes[index]); index += 1 }
                guard length >= 128, count == 1 || length > 255 else { return nil }
            }
            guard length <= bytes.count - index else { return nil }
            let value = Array(bytes[index..<index + length]); index += length
            return value
        }
    }
}
