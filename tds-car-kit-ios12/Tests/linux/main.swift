// Linux verification: drives tds-car-kit's REAL Core (ControlCipher, ScreenStream) plus the CryptoKit
// shim's Curve25519/HKDF/ChaChaPoly, to prove the shim is a behaviour-correct CryptoKit replacement.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) { if !ok { failures += 1; print("FAIL \(line): \(what)") } }

// 1. Shim Curve25519 key agreement + signing round-trips (the wrappers, not just the primitives).
let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
let ab = try a.sharedSecretFromKeyAgreement(with: b.publicKey).withUnsafeBytes { Data($0) }
let ba = try b.sharedSecretFromKeyAgreement(with: a.publicKey).withUnsafeBytes { Data($0) }
check(ab == ba && ab.count == 32, "X25519 agreement matches")
let signer = Curve25519.Signing.PrivateKey()
let msg = Data("carplay frame".utf8)
let sig = try signer.signature(for: msg)
check(signer.publicKey.isValidSignature(sig, for: msg), "Ed25519 verify")
check(!signer.publicKey.isValidSignature(sig, for: msg + Data([0])), "Ed25519 rejects tampered message")
let reloaded = try Curve25519.Signing.PrivateKey(rawRepresentation: signer.rawRepresentation)
check(reloaded.publicKey.rawRepresentation == signer.publicKey.rawRepresentation, "Ed25519 key reload is stable")

// 2. HKDF determinism + ChaChaPoly AEAD tamper detection (through the shim types the Core uses).
let ikm = SymmetricKey(data: Data(repeating: 7, count: 32))
let k1 = HKDF<SHA512>.deriveKey(inputKeyMaterial: ikm, salt: Data("Salt".utf8), info: Data("Info".utf8), outputByteCount: 32)
let k2 = HKDF<SHA512>.deriveKey(inputKeyMaterial: ikm, salt: Data("Salt".utf8), info: Data("Info".utf8), outputByteCount: 32)
check(k1.withUnsafeBytes { Data($0) } == k2.withUnsafeBytes { Data($0) }, "HKDF is deterministic")
let nonce = try ChaChaPoly.Nonce(data: Data(count: 12))
var box = ChaChaPoly.seal(Data("secret".utf8), using: k1, nonce: nonce, authenticating: Data("aad".utf8))
check((try? ChaChaPoly.open(box, using: k1, authenticating: Data("aad".utf8))) == Data("secret".utf8), "AEAD round-trip")
check((try? ChaChaPoly.open(box, using: k1, authenticating: Data("AAD".utf8))) == nil, "AEAD rejects wrong aad")

// 3. tds-car-kit's REAL ControlCipher: a client/server pair with swapped keys exchanges multi-chunk data.
let readKey = SymmetricKey(size: .bits256), writeKey = SymmetricKey(size: .bits256)
let server = ControlCipher(readKey: readKey, writeKey: writeKey)
let client = ControlCipher(readKey: writeKey, writeKey: readKey)
let big = Data((0..<40000).map { UInt8($0 & 0xff) })   // spans several 16 KiB chunks
let onWire = try server.encrypt(big)
check(try client.receive(onWire) == big, "ControlCipher 40 KB round-trip")
check((try? client.receive(Data([9, 9]))) != nil, "ControlCipher tolerates a partial follow-up frame")

// 4. tds-car-kit's REAL ScreenStream: build an encrypted video frame exactly as the AirPlay sender does,
//    feed it in, and confirm it decrypts to the right Annex-B access unit.
let secret = SymmetricKey(size: .bits256)
let connectionID: UInt64 = 42
let stream = ScreenStream(secret: secret, connectionID: connectionID)
let videoKey = ScreenStreamSender.deriveKey(secret, connectionID: connectionID)
let nal = Data([0x65]) + Data(repeating: 0xAB, count: 64)                    // one IDR NAL
let payload = ScreenStreamSender.lengthPrefixed([nal])
let frame = ScreenStreamSender.seal(payload, key: videoKey, counter: 0)
let units = try stream.append(frame)
let expected = Data([0, 0, 0, 1]) + nal
check(units == [expected], "ScreenStream decrypts a sealed frame to Annex-B")
// A second frame on the next counter must also decode (proves the receiver's counter tracking).
check(try stream.append(ScreenStreamSender.seal(payload, key: videoKey, counter: 1)) == [expected], "ScreenStream advances counter")
// A tampered frame must fail closed.
var bad = ScreenStreamSender.seal(payload, key: videoKey, counter: 2); bad[200] ^= 1
check((try? ScreenStream(secret: secret, connectionID: connectionID).append(bad)) == nil, "ScreenStream rejects a tampered frame")

print(failures == 0 ? "fork core verification passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

/// Mirrors the AirPlay sender side of ScreenStream, so the real receiver code can be round-tripped.
enum ScreenStreamSender {
    static func deriveKey(_ secret: SymmetricKey, connectionID: UInt64) -> SymmetricKey {
        HKDF<SHA512>.deriveKey(inputKeyMaterial: secret, salt: Data("DataStream-Salt\(connectionID)".utf8),
                               info: Data("DataStream-Output-Encryption-Key".utf8), outputByteCount: 32)
    }
    static func lengthPrefixed(_ nals: [Data]) -> Data {
        var out = Data()
        for n in nals { for s in stride(from: 24, through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: n.count >> s)) }; out.append(n) }
        return out
    }
    static func seal(_ payload: Data, key: SymmetricKey, counter: UInt64) -> Data {
        var header = Data(count: 128)
        let length = payload.count + 16
        for i in 0..<4 { header[i] = UInt8(truncatingIfNeeded: length >> (i * 8)) }
        header[4] = 0   // encrypted video record
        var nonce = Data(count: 4)
        for shift in stride(from: 0, through: 56, by: 8) { nonce.append(UInt8(truncatingIfNeeded: counter >> shift)) }
        let box = ChaChaPoly.seal(payload, using: key, nonce: try! ChaChaPoly.Nonce(data: nonce), authenticating: header)
        return header + box.ciphertext + box.tag
    }
}
