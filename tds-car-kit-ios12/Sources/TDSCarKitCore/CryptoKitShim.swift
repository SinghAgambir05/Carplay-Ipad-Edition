// SPDX-License-Identifier: GPL-3.0-or-later
// iOS 12 CryptoKit compatibility shim for TDSCarKitCore.
// CryptoKit needs iOS 13; this re-exposes exactly the surface TDSCarKitCore uses, backed by
// CommonCrypto (SHA/HMAC) and the vendored Curve25519 + ChaCha20-Poly1305 below (RFC-verified).
// Only what the code calls is implemented.
#if canImport(CommonCrypto)
import CommonCrypto
#endif
import Foundation

// MARK: free helpers

func sha512(_ parts: Data...) -> Data { digest(parts, CC_SHA512_DIGEST_LENGTH) { CC_SHA512($0, $1, $2) } }
func sha256(_ data: Data) -> Data { digest([data], CC_SHA256_DIGEST_LENGTH) { CC_SHA256($0, $1, $2) } }
func sha1(_ data: Data) -> Data { digest([data], CC_SHA1_DIGEST_LENGTH) { CC_SHA1($0, $1, $2) } }

private func digest(_ parts: [Data], _ length: Int32, _ fn: (UnsafeRawPointer?, CC_LONG, UnsafeMutablePointer<UInt8>?) -> UnsafeMutablePointer<UInt8>?) -> Data {
    var joined = Data()
    parts.forEach { joined.append($0) }
    var out = [UInt8](repeating: 0, count: Int(length))
    joined.withUnsafeBytes { _ = fn($0.baseAddress, CC_LONG($0.count), &out) }
    return Data(out)
}

func randomBytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }

func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
}

private func hmacSHA512(_ key: Data, _ message: Data) -> Data {
    var out = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
    key.withUnsafeBytes { k in message.withUnsafeBytes { m in
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), k.baseAddress, k.count, m.baseAddress, m.count, &out)
    } }
    return Data(out)
}

// MARK: CryptoKit-shaped API

public struct SymmetricKey {
    let bytes: Data
    public init<D: Sequence>(data: D) where D.Element == UInt8 { bytes = Data(data) }
    public init(size: SymmetricKeySize) { bytes = randomBytes(size.bitCount / 8) }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
}
public struct SymmetricKeySize { public let bitCount: Int; public static let bits256 = SymmetricKeySize(bitCount: 256) }

public struct SharedSecret {
    let bytes: Data
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
}

public enum SHA512 { public static func hash(data: Data) -> Data { sha512(data) } }
public enum SHA256 { public static func hash(data: Data) -> Data { sha256(data) } }
public enum Insecure { public enum SHA1 { public static func hash(data: Data) -> Data { sha1(data) } } }

// Only HKDF<SHA512> is used. shortcut: SHA-512 only; add other hashes if a caller needs them.
public enum HKDF<H> {
    public static func deriveKey(inputKeyMaterial ikm: SymmetricKey, salt: Data, info: Data, outputByteCount: Int) -> SymmetricKey {
        let prk = hmacSHA512(salt.isEmpty ? Data(count: Int(CC_SHA512_DIGEST_LENGTH)) : salt, ikm.bytes)
        var okm = Data(), previous = Data(), counter: UInt8 = 1
        while okm.count < outputByteCount {
            previous = hmacSHA512(prk, previous + info + Data([counter]))
            okm.append(previous); counter += 1
        }
        return SymmetricKey(data: okm.prefix(outputByteCount))
    }
}

public enum ChaChaPoly {
    public struct Nonce {
        let data: Data
        public init() { data = randomBytes(12) }
        public init<D: Sequence>(data: D) throws where D.Element == UInt8 {
            self.data = Data(data)
            guard self.data.count == 12 else { throw CryptoKitError.incorrectParameterSize }
        }
    }
    public struct SealedBox {
        public let ciphertext: Data
        public let tag: Data
        let nonce: Data
        public init(nonce: Nonce, ciphertext: Data, tag: Data) throws {
            guard tag.count == 16 else { throw CryptoKitError.incorrectParameterSize }
            self.nonce = nonce.data; self.ciphertext = Data(ciphertext); self.tag = Data(tag)
        }
        init(nonce: Data, ciphertext: Data, tag: Data) { self.nonce = nonce; self.ciphertext = ciphertext; self.tag = tag }
    }
    public static func seal<A: DataProtocol>(_ message: Data, using key: SymmetricKey, nonce: Nonce, authenticating aad: A) -> SealedBox {
        let combined = AEADImpl.seal(message, key: key.bytes, nonce: nonce.data, aad: Data(aad))
        return SealedBox(nonce: nonce.data, ciphertext: combined.dropLast(16), tag: combined.suffix(16))
    }
    public static func seal(_ message: Data, using key: SymmetricKey, nonce: Nonce) -> SealedBox {
        seal(message, using: key, nonce: nonce, authenticating: Data())
    }
    public static func open<A: DataProtocol>(_ box: SealedBox, using key: SymmetricKey, authenticating aad: A) throws -> Data {
        guard let plain = AEADImpl.open(box.ciphertext + box.tag, key: key.bytes, nonce: box.nonce, aad: Data(aad)) else {
            throw CryptoKitError.authenticationFailure
        }
        return plain
    }
    public static func open(_ box: SealedBox, using key: SymmetricKey) throws -> Data { try open(box, using: key, authenticating: Data()) }
}

public enum CryptoKitError: Error { case incorrectParameterSize, authenticationFailure, invalidKey }

public enum Curve25519 {
    public enum KeyAgreement {
        public struct PublicKey {
            public let rawRepresentation: Data
            public init(rawRepresentation: Data) throws {
                guard rawRepresentation.count == 32 else { throw CryptoKitError.invalidKey }
                self.rawRepresentation = Data(rawRepresentation)
            }
        }
        public struct PrivateKey {
            private let scalar: Data
            public init() { scalar = randomBytes(32) }
            public var publicKey: PublicKey { try! PublicKey(rawRepresentation: CurveImpl.x25519(secret: scalar)) }
            public func sharedSecretFromKeyAgreement(with peer: PublicKey) throws -> SharedSecret {
                let shared = CurveImpl.x25519(secret: scalar, publicKey: peer.rawRepresentation)
                guard shared.contains(where: { $0 != 0 }) else { throw CryptoKitError.invalidKey }  // reject all-zero (low-order point)
                return SharedSecret(bytes: shared)
            }
        }
    }
    public enum Signing {
        public struct PublicKey {
            public let rawRepresentation: Data
            public init(rawRepresentation: Data) throws {
                guard rawRepresentation.count == 32 else { throw CryptoKitError.invalidKey }
                self.rawRepresentation = Data(rawRepresentation)
            }
            public func isValidSignature(_ signature: Data, for data: Data) -> Bool {
                CurveImpl.ed25519Verify(signature, message: data, publicKey: rawRepresentation)
            }
        }
        public struct PrivateKey {
            private let seed: Data
            public init() { seed = randomBytes(32) }
            public init(rawRepresentation: Data) throws {
                guard rawRepresentation.count == 32 else { throw CryptoKitError.invalidKey }
                seed = Data(rawRepresentation)
            }
            public var rawRepresentation: Data { seed }
            public var publicKey: PublicKey { try! PublicKey(rawRepresentation: CurveImpl.ed25519PublicKey(seed: seed)) }
            public func signature(for data: Data) throws -> Data { CurveImpl.ed25519Sign(data, seed: seed) }
        }
    }
}

// MARK: vendored primitives (RFC 7748 / 8032 / 8439), namespaced to avoid clashing with the API above


/// X25519 and Ed25519, after the public-domain TweetNaCl reference code. CryptoKit needs iOS 13.
enum CurveImpl {
    private typealias Field = [Int64]   // 16 limbs, radix 2^16

    private static let zero = Field(repeating: 0, count: 16)
    private static let one: Field = [1] + Field(repeating: 0, count: 15)
    private static let base9 = Data([9] + [UInt8](repeating: 0, count: 31))
    private static let a121665: Field = [0xDB41, 1] + Field(repeating: 0, count: 14)
    private static let d: Field = [0x78a3, 0x1359, 0x4dca, 0x75eb, 0xd8ab, 0x4141, 0x0a4d, 0x0070,
                                   0xe898, 0x7779, 0x4079, 0x8cc7, 0xfe73, 0x2b6f, 0x6cee, 0x5203]
    private static let d2: Field = [0xf159, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
                                    0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406]
    private static let baseX: Field = [0xd51a, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
                                       0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169]
    private static let baseY: Field = [0x6658] + Field(repeating: 0x6666, count: 15)
    private static let sqrtM1: Field = [0xa0b0, 0x4a0e, 0x1b27, 0xc4ee, 0xe478, 0xad2f, 0x1806, 0x2f43,
                                        0xd7a7, 0x3dfb, 0x0099, 0x2b4d, 0xdf0b, 0x4fc1, 0x2480, 0x2b83]
    private static let order: [Int64] = [0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
                                         0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
                                         0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10]

    // MARK: Field arithmetic mod 2^255 - 19

    private static func carry(_ o: inout Field) {
        for i in 0..<16 {
            o[i] += 1 << 16
            let c = o[i] >> 16
            if i < 15 { o[i + 1] += c - 1 } else { o[0] += 38 * (c - 1) }
            o[i] -= c << 16
        }
    }

    private static func select(_ p: inout Field, _ q: inout Field, _ bit: Int64) {
        let mask = ~(bit - 1)
        for i in 0..<16 {
            let t = mask & (p[i] ^ q[i])
            p[i] ^= t
            q[i] ^= t
        }
    }

    private static func add(_ a: Field, _ b: Field) -> Field {
        var o = a
        for i in 0..<16 { o[i] += b[i] }
        return o
    }

    private static func sub(_ a: Field, _ b: Field) -> Field {
        var o = a
        for i in 0..<16 { o[i] -= b[i] }
        return o
    }

    private static func mul(_ a: Field, _ b: Field) -> Field {
        var t = [Int64](repeating: 0, count: 31)
        for i in 0..<16 { for j in 0..<16 { t[i + j] += a[i] * b[j] } }
        for i in 0..<15 { t[i] += 38 * t[i + 16] }
        var o = Field(t[0..<16])
        carry(&o)
        carry(&o)
        return o
    }

    private static func pack(_ n: Field) -> Data {
        var t = n
        carry(&t); carry(&t); carry(&t)
        for _ in 0..<2 {
            var m = zero
            m[0] = t[0] - 0xffed
            for i in 1..<15 {
                m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1)
                m[i - 1] &= 0xffff
            }
            m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1)
            let borrow = (m[15] >> 16) & 1
            m[14] &= 0xffff
            select(&t, &m, 1 - borrow)
        }
        return Data(t.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] })
    }

    private static func unpack(_ data: Data) -> Field {
        let n = [UInt8](data)
        var o = (0..<16).map { Int64(n[2 * $0]) + Int64(n[2 * $0 + 1]) << 8 }
        o[15] &= 0x7fff
        return o
    }

    private static func isOdd(_ a: Field) -> Int64 { return Int64(pack(a)[0] & 1) }

    private static func power(_ x: Field, from top: Int, skipping skipped: Set<Int>) -> Field {
        var c = x
        for a in (0...top).reversed() {
            c = mul(c, c)
            if !skipped.contains(a) { c = mul(c, x) }
        }
        return c
    }

    private static func inverse(_ x: Field) -> Field { return power(x, from: 253, skipping: [2, 4]) }

    // MARK: X25519

    static func x25519(secret: Data, publicKey: Data = base9) -> Data {
        var z = [UInt8](secret)
        z[31] = (z[31] & 127) | 64
        z[0] &= 248
        let x = unpack(publicKey)
        var a = one, b = x, c = zero, d = one
        for i in (0...254).reversed() {
            let r = Int64((z[i >> 3] >> UInt8(i & 7)) & 1)
            select(&a, &b, r)
            select(&c, &d, r)
            var e = add(a, c)
            a = sub(a, c)
            c = add(b, d)
            b = sub(b, d)
            d = mul(e, e)
            let f = mul(a, a)
            a = mul(c, a)
            c = mul(b, e)
            e = add(a, c)
            a = sub(a, c)
            b = mul(a, a)
            c = sub(d, f)
            a = mul(c, a121665)
            a = add(a, d)
            c = mul(c, a)
            a = mul(d, f)
            d = mul(b, x)
            b = mul(e, e)
            select(&a, &b, r)
            select(&c, &d, r)
        }
        return pack(mul(a, inverse(c)))
    }

    // MARK: Ed25519

    private typealias Point = [Field]   // extended coordinates X, Y, Z, T

    private static func addPoint(_ p: Point, _ q: Point) -> Point {
        let a = mul(sub(p[1], p[0]), sub(q[1], q[0]))
        let b = mul(add(p[0], p[1]), add(q[0], q[1]))
        let c = mul(mul(p[3], q[3]), d2)
        var d = mul(p[2], q[2])
        d = add(d, d)
        let e = sub(b, a), f = sub(d, c), g = add(d, c), h = add(b, a)
        return [mul(e, f), mul(h, g), mul(g, f), mul(e, h)]
    }

    private static func scalarMultiply(_ point: Point, _ scalar: Data) -> Point {
        let s = [UInt8](scalar)
        var p: Point = [zero, one, one, zero], q = point
        for i in (0...255).reversed() {
            let bit = Int64((s[i / 8] >> UInt8(i & 7)) & 1)
            for k in 0..<4 { select(&p[k], &q[k], bit) }
            q = addPoint(q, p)
            p = addPoint(p, p)
            for k in 0..<4 { select(&p[k], &q[k], bit) }
        }
        return p
    }

    private static var basePoint: Point { return [baseX, baseY, one, mul(baseX, baseY)] }

    private static func packPoint(_ p: Point) -> Data {
        let zi = inverse(p[2])
        var r = pack(mul(p[1], zi))
        r[31] ^= UInt8(isOdd(mul(p[0], zi))) << 7
        return r
    }

    private static func unpackNegative(_ data: Data) -> Point? {
        let y = unpack(data)
        // Reject non-canonical encodings.
        var canonical = [UInt8](data)
        canonical[31] &= 0x7f
        guard pack(y) == Data(canonical) else { return nil }
        let y2 = mul(y, y)
        let num = sub(y2, one), den = add(one, mul(y2, d))
        let den2 = mul(den, den), den4 = mul(den2, den2)
        var t = mul(mul(mul(den4, den2), num), den)
        t = power(t, from: 250, skipping: [1])
        var x = mul(mul(mul(mul(t, num), den), den), den)
        if pack(mul(mul(x, x), den)) != pack(num) { x = mul(x, sqrtM1) }
        guard pack(mul(mul(x, x), den)) == pack(num) else { return nil }
        if isOdd(x) == Int64(data[data.startIndex + 31] >> 7) { x = sub(zero, x) }
        return [x, y, one, mul(x, y)]
    }

    private static func reduce(_ input: [Int64]) -> Data {
        var x = input
        for i in (32...63).reversed() {
            var c: Int64 = 0
            for j in (i - 32)..<(i - 12) {
                x[j] += c - 16 * x[i] * order[j - (i - 32)]
                c = (x[j] + 128) >> 8
                x[j] -= c << 8
            }
            x[i - 12] += c
            x[i] = 0
        }
        var c: Int64 = 0
        for j in 0..<32 {
            x[j] += c - (x[31] >> 4) * order[j]
            c = x[j] >> 8
            x[j] &= 255
        }
        for j in 0..<32 { x[j] -= c * order[j] }
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            x[i + 1] += x[i] >> 8
            out[i] = UInt8(truncatingIfNeeded: x[i])
        }
        return Data(out)
    }

    private static func reduce(_ hash: Data) -> Data { return reduce(hash.map { Int64($0) }) }

    private static func expand(_ seed: Data) -> [UInt8] {
        var h = [UInt8](sha512(seed))
        h[0] &= 248
        h[31] = (h[31] & 127) | 64
        return h
    }

    static func ed25519PublicKey(seed: Data) -> Data {
        return packPoint(scalarMultiply(basePoint, Data(expand(seed)[0..<32])))
    }

    static func ed25519Sign(_ message: Data, seed: Data) -> Data {
        let h = expand(seed)
        let publicKey = packPoint(scalarMultiply(basePoint, Data(h[0..<32])))
        let r = reduce(sha512(Data(h[32..<64]), message))
        let bigR = packPoint(scalarMultiply(basePoint, r))
        let k = [UInt8](reduce(sha512(bigR, publicKey, message)))
        var x = [Int64](repeating: 0, count: 64)
        for (i, byte) in r.enumerated() { x[i] = Int64(byte) }
        for i in 0..<32 { for j in 0..<32 { x[i + j] += Int64(k[i]) * Int64(h[j]) } }
        return bigR + reduce(x)
    }

    static func ed25519Verify(_ signature: Data, message: Data, publicKey: Data) -> Bool {
        guard signature.count == 64, publicKey.count == 32, let q = unpackNegative(publicKey) else { return false }
        let r = Data(signature.prefix(32)), s = Data(signature.suffix(32))
        // s must be below the group order, otherwise signatures are malleable.
        let sBytes = [UInt8](s)
        guard let top = (0..<32).reversed().first(where: { Int64(sBytes[$0]) != order[$0] }),
              Int64(sBytes[top]) < order[top] else { return false }
        let k = reduce(sha512(r, publicKey, message))
        let p = addPoint(scalarMultiply(q, k), scalarMultiply(basePoint, s))
        return constantTimeEqual(packPoint(p), r)
    }
}



/// ChaCha20-Poly1305 (RFC 8439). CryptoKit needs iOS 13.
enum AEADImpl {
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
