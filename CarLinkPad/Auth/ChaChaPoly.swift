import CommonCrypto
import Foundation

func hkdfSHA512(_ key: Data, salt: String, info: String) -> Data {
    func hmac(_ key: Data, _ message: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 64)
        key.withUnsafeBytes { k in
            message.withUnsafeBytes { m in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), k.baseAddress, k.count, m.baseAddress, m.count, &out)
            }
        }
        return Data(out)
    }
    // 32 bytes of output need only the first expand block.
    return Data(hmac(hmac(Data(salt.utf8), key), Data(info.utf8) + Data([1])).prefix(32))
}

/// ChaCha20-Poly1305 (RFC 8439). CryptoKit needs iOS 13.
enum ChaChaPoly {
    static func nonce(_ label: String) -> Data { return Data(count: 4) + Data(label.utf8) }

    static func nonce(_ counter: UInt64) -> Data {
        return Data(count: 4) + Data((0..<8).map { UInt8(truncatingIfNeeded: counter >> UInt64(8 * $0)) })
    }

    /// Returns ciphertext followed by the 16-byte tag.
    static func seal(_ plaintext: Data, key: Data, nonce: Data, aad: Data = Data()) -> Data {
        let ciphertext = xor(plaintext, key: key, nonce: nonce)
        return ciphertext + tag(ciphertext, key: key, nonce: nonce, aad: aad)
    }

    static func open(_ sealed: Data, key: Data, nonce: Data, aad: Data = Data()) -> Data? {
        guard sealed.count >= 16 else { return nil }
        let ciphertext = Data(sealed.dropLast(16))
        guard constantTimeEqual(tag(ciphertext, key: key, nonce: nonce, aad: aad), Data(sealed.suffix(16))) else { return nil }
        return xor(ciphertext, key: key, nonce: nonce)
    }

    private static func word(_ b: [UInt8], _ i: Int) -> UInt32 {
        return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }

    private static func block(_ key: [UInt8], _ nonce: [UInt8], _ counter: UInt32) -> [UInt8] {
        let initial: [UInt32] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]
            + (0..<8).map { word(key, 4 * $0) } + [counter] + (0..<3).map { word(nonce, 4 * $0) }
        var s = initial
        func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { return x << n | x >> (32 - n) }
            s[a] = s[a] &+ s[b]; s[d] = rotate(s[d] ^ s[a], 16)
            s[c] = s[c] &+ s[d]; s[b] = rotate(s[b] ^ s[c], 12)
            s[a] = s[a] &+ s[b]; s[d] = rotate(s[d] ^ s[a], 8)
            s[c] = s[c] &+ s[d]; s[b] = rotate(s[b] ^ s[c], 7)
        }
        for _ in 0..<10 {
            quarter(0, 4, 8, 12); quarter(1, 5, 9, 13); quarter(2, 6, 10, 14); quarter(3, 7, 11, 15)
            quarter(0, 5, 10, 15); quarter(1, 6, 11, 12); quarter(2, 7, 8, 13); quarter(3, 4, 9, 14)
        }
        var out = [UInt8]()
        out.reserveCapacity(64)
        for i in 0..<16 {
            let v = s[i] &+ initial[i]
            for shift: UInt32 in [0, 8, 16, 24] { out.append(UInt8(truncatingIfNeeded: v >> shift)) }
        }
        return out
    }

    private static func xor(_ data: Data, key: Data, nonce: Data) -> Data {
        let k = [UInt8](key), n = [UInt8](nonce)
        var out = [UInt8](data)
        var counter: UInt32 = 1
        var offset = 0
        while offset < out.count {
            let stream = block(k, n, counter)
            for i in 0..<min(64, out.count - offset) { out[offset + i] ^= stream[i] }
            offset += 64
            counter += 1
        }
        return Data(out)
    }

    private static func tag(_ ciphertext: Data, key: Data, nonce: Data, aad: Data) -> Data {
        func padded(_ d: Data) -> Data { return d + Data(count: (16 - d.count % 16) % 16) }
        func length(_ d: Data) -> Data { return Data((0..<8).map { UInt8(truncatingIfNeeded: d.count >> (8 * $0)) }) }
        let message = [UInt8](padded(aad) + padded(ciphertext) + length(aad) + length(ciphertext))
        return poly1305(message, key: Array(block([UInt8](key), [UInt8](nonce), 0)[0..<32]))
    }

    /// `message` is always a multiple of 16 bytes here because the AEAD construction pads it. 26-bit limbs.
    private static func poly1305(_ message: [UInt8], key: [UInt8]) -> Data {
        let mask: UInt64 = 0x3ffffff
        let r0 = UInt64(word(key, 0)) & 0x3ffffff
        let r1 = UInt64(word(key, 3) >> 2) & 0x3ffff03
        let r2 = UInt64(word(key, 6) >> 4) & 0x3ffc0ff
        let r3 = UInt64(word(key, 9) >> 6) & 0x3f03fff
        let r4 = UInt64(word(key, 12) >> 8) & 0x00fffff
        let s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5
        var h0: UInt64 = 0, h1: UInt64 = 0, h2: UInt64 = 0, h3: UInt64 = 0, h4: UInt64 = 0
        for i in stride(from: 0, to: message.count, by: 16) {
            h0 += UInt64(word(message, i)) & mask
            h1 += UInt64(word(message, i + 3) >> 2) & mask
            h2 += UInt64(word(message, i + 6) >> 4) & mask
            h3 += UInt64(word(message, i + 9) >> 6) & mask
            h4 += UInt64(word(message, i + 12) >> 8) | (1 << 24)
            let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
            var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
            var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
            var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
            var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0
            d1 += d0 >> 26; h0 = d0 & mask
            d2 += d1 >> 26; h1 = d1 & mask
            d3 += d2 >> 26; h2 = d2 & mask
            d4 += d3 >> 26; h3 = d3 & mask
            h0 += (d4 >> 26) * 5; h4 = d4 & mask
            h1 += h0 >> 26; h0 &= mask
        }
        h2 += h1 >> 26; h1 &= mask
        h3 += h2 >> 26; h2 &= mask
        h4 += h3 >> 26; h3 &= mask
        h0 += (h4 >> 26) * 5; h4 &= mask
        h1 += h0 >> 26; h0 &= mask
        // Subtract p if h >= p, without branching on secret data.
        var g0 = h0 + 5, g1 = h1, g2 = h2, g3 = h3
        g1 += g0 >> 26; g0 &= mask
        g2 += g1 >> 26; g1 &= mask
        g3 += g2 >> 26; g2 &= mask
        let g4 = (h4 + (g3 >> 26)) &- (1 << 26)
        g3 &= mask
        let useG = (g4 >> 63) &- 1
        h0 = (h0 & ~useG) | (g0 & useG)
        h1 = (h1 & ~useG) | (g1 & useG)
        h2 = (h2 & ~useG) | (g2 & useG)
        h3 = (h3 & ~useG) | (g3 & useG)
        h4 = (h4 & ~useG) | (g4 & mask & useG)
        let words = [h0 | h1 << 26, h1 >> 6 | h2 << 20, h2 >> 12 | h3 << 14, h3 >> 18 | h4 << 8]
        var out = Data()
        var carry: UInt64 = 0
        for i in 0..<4 {
            carry += (words[i] & 0xffffffff) + UInt64(word(key, 16 + 4 * i))
            for shift: UInt64 in [0, 8, 16, 24] { out.append(UInt8(truncatingIfNeeded: carry >> shift)) }
            carry >>= 32
        }
        return out
    }
}
