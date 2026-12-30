import Foundation

/// X25519 and Ed25519, after the public-domain TweetNaCl reference code. CryptoKit needs iOS 13.
enum Curve25519 {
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
