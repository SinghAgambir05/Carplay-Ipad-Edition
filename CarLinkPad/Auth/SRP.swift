import CommonCrypto
import Foundation

func sha512(_ parts: Data...) -> Data {
    var ctx = CC_SHA512_CTX()
    CC_SHA512_Init(&ctx)
    for part in parts {
        part.withUnsafeBytes { _ = CC_SHA512_Update(&ctx, $0.baseAddress, CC_LONG($0.count)) }
    }
    var out = [UInt8](repeating: 0, count: 64)
    CC_SHA512_Final(&out, &ctx)
    return Data(out)
}

func randomBytes(_ count: Int) -> Data {
    // SystemRandomNumberGenerator is arc4random-backed on iOS, so this is cryptographically secure.
    return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
}

func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
}

/// Fixed-width modular arithmetic for the 3072-bit SRP group (RFC 5054). Limbs are little-endian.
/// CryptoKit does not exist before iOS 13, so this has to be written out.
enum Group3072 {
    typealias Num = [UInt64]
    static let limbs = 48
    static let byteCount = 384
    private static let hexN =
        "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74" +
        "020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f1437" +
        "4fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" +
        "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf05" +
        "98da48361c55d39a69163fa8fd24cf5f83655d23dca3ad961c62f356208552bb" +
        "9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b" +
        "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf695581718" +
        "3995497cea956ae515d2261898fa051015728e5a8aaac42dad33170d04507a33" +
        "a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7" +
        "abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864" +
        "d87602733ec86a64521f2b18177b200cbbe117577a615d6c770988c0bad946e2" +
        "08e24fa074e5ab3143db5bfce0fd108e4b82d120a93ad2caffffffffffffffff"
    static let nBytes: Data = {
        let chars = Array(hexN.utf8)
        return Data(stride(from: 0, to: chars.count, by: 2).map {
            UInt8(String(decoding: chars[$0..<$0 + 2], as: UTF8.self), radix: 16)!
        })
    }()
    static let n: Num = num(nBytes)!
    /// -N^-1 mod 2^64, by Newton iteration.
    private static let n0: UInt64 = {
        var inv: UInt64 = 1
        for _ in 0..<6 { inv = inv &* (2 &- n[0] &* inv) }
        return 0 &- inv
    }()
    private static let r2: Num = {
        var x = num(Data([1]))!
        for _ in 0..<(2 * 64 * limbs) { x = add(x, x) }
        return x
    }()

    /// Big-endian bytes to limbs; nil if the value does not fit in 3072 bits.
    static func num(_ data: Data) -> Num? {
        let bytes = Array(data.drop { $0 == 0 })
        guard bytes.count <= byteCount else { return nil }
        var out = Num(repeating: 0, count: limbs)
        for (i, byte) in bytes.reversed().enumerated() { out[i / 8] |= UInt64(byte) << UInt64(8 * (i % 8)) }
        return out
    }

    static func bytes(_ x: Num) -> Data {
        return Data((0..<byteCount).reversed().map { UInt8(truncatingIfNeeded: x[$0 / 8] >> UInt64(8 * ($0 % 8))) })
    }

    static func isLess(_ a: Num, _ b: Num) -> Bool {
        for i in (0..<limbs).reversed() where a[i] != b[i] { return a[i] < b[i] }
        return false
    }

    static func isZero(_ a: Num) -> Bool { return a.allSatisfy { $0 == 0 } }

    private static func subtractN(_ a: Num) -> Num {
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<limbs {
            let (d1, b1) = a[i].subtractingReportingOverflow(n[i])
            let (d2, b2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (b1 || b2) ? 1 : 0
        }
        return out
    }

    /// Inputs must already be below N.
    static func add(_ a: Num, _ b: Num) -> Num {
        var out = a
        var carry: UInt64 = 0
        for i in 0..<limbs {
            let (s1, c1) = a[i].addingReportingOverflow(b[i])
            let (s2, c2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (c1 || c2) ? 1 : 0
        }
        return (carry == 1 || !isLess(out, n)) ? subtractN(out) : out
    }

    /// Montgomery product a*b*R^-1 mod N.
    private static func mont(_ a: Num, _ b: Num) -> Num {
        var t = Num(repeating: 0, count: limbs + 2)
        t.withUnsafeMutableBufferPointer { t in
            a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in n.withUnsafeBufferPointer { n in
                func step(_ x: UInt64, _ y: UInt64, _ acc: UInt64, _ carry: inout UInt64) -> UInt64 {
                    let p = x.multipliedFullWidth(by: y)
                    let (l1, c1) = p.low.addingReportingOverflow(acc)
                    let (l2, c2) = l1.addingReportingOverflow(carry)
                    carry = p.high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
                    return l2
                }
                for i in 0..<limbs {
                    var carry: UInt64 = 0
                    for j in 0..<limbs { t[j] = step(a[j], b[i], t[j], &carry) }
                    var (sum, over) = t[limbs].addingReportingOverflow(carry)
                    t[limbs] = sum
                    t[limbs + 1] = over ? 1 : 0
                    let m = t[0] &* n0
                    carry = 0
                    _ = step(m, n[0], t[0], &carry)
                    for j in 1..<limbs { t[j - 1] = step(m, n[j], t[j], &carry) }
                    (sum, over) = t[limbs].addingReportingOverflow(carry)
                    t[limbs - 1] = sum
                    t[limbs] = t[limbs + 1] &+ (over ? 1 : 0)
                }
            } } }
        }
        let low = Num(t[0..<limbs])
        return (t[limbs] != 0 || !isLess(low, n)) ? subtractN(low) : low
    }

    static func multiply(_ a: Num, _ b: Num) -> Num { return mont(mont(a, r2), b) }

    static func power(_ base: Num, _ exponent: Data) -> Num {
        let one = num(Data([1]))!
        let b = mont(base, r2)
        var acc = mont(one, r2)
        for byte in exponent {
            for bit in (0..<8).reversed() {
                acc = mont(acc, acc)
                let product = mont(acc, b)
                if byte >> UInt8(bit) & 1 == 1 { acc = product }
            }
        }
        return mont(acc, one)
    }
}

/// SRP-6a server with the HomeKit Accessory Protocol parameters: 3072-bit group, g = 5, SHA-512.
/// Every group element is hashed at its full 384-byte width.
final class SRPServer {
    static let username = Data("Pair-Setup".utf8)
    let salt: Data
    let publicKey: Data
    private let verifier: Group3072.Num
    private let secret: Data

    init(password: String, salt: Data = randomBytes(16), secret: Data = randomBytes(32)) {
        self.salt = salt
        self.secret = secret
        let g = Group3072.num(Data([5]))!
        let x = sha512(salt, sha512(SRPServer.username, Data(":".utf8), Data(password.utf8)))
        verifier = Group3072.power(g, x)
        // k is reduced implicitly: a 512-bit hash is always below the 3072-bit modulus.
        let k = Group3072.num(sha512(Group3072.nBytes, Group3072.bytes(g)))!
        publicKey = Group3072.bytes(Group3072.add(Group3072.multiply(k, verifier), Group3072.power(g, secret)))
    }

    /// Returns the session key and server proof, or nil when the client's proof (so its PIN) is wrong.
    func verify(clientPublicKey: Data, clientProof: Data) -> (sessionKey: Data, proof: Data)? {
        guard let a = Group3072.num(clientPublicKey), Group3072.isLess(a, Group3072.n), !Group3072.isZero(a) else { return nil }
        let aBytes = Group3072.bytes(a)
        let u = sha512(aBytes, publicKey)
        let shared = Group3072.power(Group3072.multiply(a, Group3072.power(verifier, u)), secret)
        let key = sha512(Group3072.bytes(shared))
        let hashN = sha512(Group3072.nBytes), hashG = sha512(Data([5]))
        let mixed = Data(zip(hashN, hashG).map { $0 ^ $1 })
        let expected = sha512(mixed, sha512(SRPServer.username), salt, aBytes, publicKey, key)
        guard constantTimeEqual(expected, clientProof) else { return nil }
        return (key, sha512(aBytes, clientProof, key))
    }
}
