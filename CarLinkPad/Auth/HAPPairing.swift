import Foundation

/// TLV8 as used by HomeKit Accessory Protocol pairing. Values over 255 bytes are split into fragments.
struct TLV8 {
    enum Tag: UInt8 {
        case method = 0, identifier = 1, salt = 2, publicKey = 3, proof = 4, encryptedData = 5
        case state = 6, error = 7, signature = 10
    }
    private(set) var items: [(UInt8, Data)] = []

    init(_ items: [(Tag, Data)] = []) { self.items = items.map { ($0.0.rawValue, $0.1) } }

    init?(_ data: Data) {
        let b = [UInt8](data)
        var i = 0
        var lastLength = 0
        while i < b.count {
            guard i + 2 <= b.count, i + 2 + Int(b[i + 1]) <= b.count else { return nil }
            let length = Int(b[i + 1])
            let value = Data(b[(i + 2)..<(i + 2 + length)])
            if let last = items.last, last.0 == b[i], lastLength == 255 {
                items[items.count - 1].1.append(value)
            } else {
                items.append((b[i], value))
            }
            lastLength = length
            i += 2 + length
        }
    }

    subscript(tag: Tag) -> Data? { return items.first { $0.0 == tag.rawValue }?.1 }

    var encoded: Data {
        var out = Data()
        for (tag, value) in items {
            var rest = value
            repeat {
                let chunk = rest.prefix(255)
                out.append(tag)
                out.append(UInt8(chunk.count))
                out.append(chunk)
                rest = Data(rest.dropFirst(chunk.count))
            } while !rest.isEmpty
        }
        return out
    }
}

/// Long-term identity of this receiver plus the controllers it trusts.
protocol PairingStore: AnyObject {
    var identifier: String { get }
    var signingSeed: Data { get }
    func publicKey(forController id: Data) -> Data?
    func save(controller id: Data, publicKey: Data)
}

/// The PIN shown on the dashboard. It changes after every wrong guess, so it cannot be brute-forced.
final class PairingPIN {
    private(set) var value = PairingPIN.make()
    var onChange: ((String) -> Void)?

    func rotate() {
        value = PairingPIN.make()
        onChange?(value)
    }

    private static func make() -> String {
        let n = String(format: "%08d", Int.random(in: 0..<100_000_000))
        return "\(n.prefix(3))-\(n.dropFirst(3).prefix(2))-\(n.suffix(3))"
    }
}

/// Server side of HAP pair-setup (SRP + PIN) and pair-verify (X25519 + Ed25519) for one connection.
final class HAPPairing {
    private enum Failure: UInt8 { case authentication = 2, unavailable = 6 }
    private let store: PairingStore
    private let pin: PairingPIN
    private var srp: SRPServer?
    private var setupKey: Data?
    private var verify: (shared: Data, key: Data, ours: Data, theirs: Data)?

    init(store: PairingStore, pin: PairingPIN) {
        self.store = store
        self.pin = pin
    }

    private func fail(_ state: UInt8, _ error: Failure) -> Data {
        srp = nil
        setupKey = nil
        verify = nil
        return TLV8([(.state, Data([state])), (.error, Data([error.rawValue]))]).encoded
    }

    func pairSetup(_ body: Data) -> Data {
        guard let tlv = TLV8(body), let state = tlv[.state]?.first else { return fail(2, .authentication) }
        switch state {
        case 1:
            let server = SRPServer(password: pin.value)
            srp = server
            return TLV8([(.state, Data([2])), (.publicKey, server.publicKey), (.salt, server.salt)]).encoded
        case 3:
            guard let server = srp, let key = tlv[.publicKey], let proof = tlv[.proof] else { return fail(4, .authentication) }
            srp = nil   // one guess per exchange
            guard let result = server.verify(clientPublicKey: key, clientProof: proof) else {
                pin.rotate()
                return fail(4, .authentication)
            }
            setupKey = result.sessionKey
            return TLV8([(.state, Data([4])), (.proof, result.proof)]).encoded
        case 5:
            return exchangeKeys(tlv) ?? fail(6, .authentication)
        default:
            return fail(state &+ 1, .unavailable)
        }
    }

    private func exchangeKeys(_ tlv: TLV8) -> Data? {
        guard let session = setupKey, let sealed = tlv[.encryptedData] else { return nil }
        let key = hkdfSHA512(session, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")
        guard let plain = ChaChaPoly.open(sealed, key: key, nonce: ChaChaPoly.nonce("PS-Msg05")),
              let inner = TLV8(plain), let id = inner[.identifier], let ltpk = inner[.publicKey],
              let signature = inner[.signature] else { return nil }
        let controllerX = hkdfSHA512(session, salt: "Pair-Setup-Controller-Sign-Salt", info: "Pair-Setup-Controller-Sign-Info")
        guard Curve25519.ed25519Verify(signature, message: controllerX + id + ltpk, publicKey: ltpk) else { return nil }
        store.save(controller: id, publicKey: ltpk)
        setupKey = nil
        pin.rotate()

        let ourID = Data(store.identifier.utf8), ourKey = Curve25519.ed25519PublicKey(seed: store.signingSeed)
        let accessoryX = hkdfSHA512(session, salt: "Pair-Setup-Accessory-Sign-Salt", info: "Pair-Setup-Accessory-Sign-Info")
        let ours = Curve25519.ed25519Sign(accessoryX + ourID + ourKey, seed: store.signingSeed)
        let reply = TLV8([(.identifier, ourID), (.publicKey, ourKey), (.signature, ours)]).encoded
        let box = ChaChaPoly.seal(reply, key: key, nonce: ChaChaPoly.nonce("PS-Msg06"))
        return TLV8([(.state, Data([6])), (.encryptedData, box)]).encoded
    }

    /// Returns the reply and, once the controller has proved its identity, the encrypted control channel.
    func pairVerify(_ body: Data) -> (reply: Data, channel: HAPSecureChannel?) {
        guard let tlv = TLV8(body), let state = tlv[.state]?.first else { return (fail(2, .authentication), nil) }
        switch state {
        case 1:
            guard let theirs = tlv[.publicKey], theirs.count == 32 else { return (fail(2, .authentication), nil) }
            let secret = randomBytes(32)
            let ours = Curve25519.x25519(secret: secret)
            let shared = Curve25519.x25519(secret: secret, publicKey: theirs)
            guard shared.contains(where: { $0 != 0 }) else { return (fail(2, .authentication), nil) }
            let key = hkdfSHA512(shared, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
            let id = Data(store.identifier.utf8)
            let signature = Curve25519.ed25519Sign(ours + id + theirs, seed: store.signingSeed)
            let inner = TLV8([(.identifier, id), (.signature, signature)]).encoded
            verify = (shared, key, ours, theirs)
            return (TLV8([(.state, Data([2])), (.publicKey, ours),
                          (.encryptedData, ChaChaPoly.seal(inner, key: key, nonce: ChaChaPoly.nonce("PV-Msg02")))]).encoded, nil)
        case 3:
            guard let v = verify, let sealed = tlv[.encryptedData],
                  let plain = ChaChaPoly.open(sealed, key: v.key, nonce: ChaChaPoly.nonce("PV-Msg03")),
                  let inner = TLV8(plain), let id = inner[.identifier], let signature = inner[.signature],
                  let ltpk = store.publicKey(forController: id),
                  Curve25519.ed25519Verify(signature, message: v.theirs + id + v.ours, publicKey: ltpk)
            else { return (fail(4, .authentication), nil) }
            verify = nil
            return (TLV8([(.state, Data([4]))]).encoded, HAPSecureChannel(sharedSecret: v.shared))
        default:
            return (fail(state &+ 1, .unavailable), nil)
        }
    }
}

/// Encrypted control channel: [length LE16][ciphertext][16-byte tag], with the length as associated data.
final class HAPSecureChannel {
    enum ChannelError: Error { case badFrame }
    private static let maxChunk = 1024
    private let readKey: Data, writeKey: Data
    private var readCounter: UInt64 = 0, writeCounter: UInt64 = 0
    private var pending = Data()

    init(sharedSecret: Data) {
        writeKey = hkdfSHA512(sharedSecret, salt: "Control-Salt", info: "Control-Read-Encryption-Key")
        readKey = hkdfSHA512(sharedSecret, salt: "Control-Salt", info: "Control-Write-Encryption-Key")
    }

    func encrypt(_ plaintext: Data) -> Data {
        var out = Data(), rest = plaintext
        while !rest.isEmpty {
            let chunk = Data(rest.prefix(HAPSecureChannel.maxChunk))
            rest = Data(rest.dropFirst(chunk.count))
            let length = Data([UInt8(chunk.count & 0xff), UInt8(chunk.count >> 8)])
            out += length + ChaChaPoly.seal(chunk, key: writeKey, nonce: ChaChaPoly.nonce(writeCounter), aad: length)
            writeCounter += 1
        }
        return out
    }

    func decrypt(_ bytes: Data) throws -> Data {
        pending.append(bytes)
        var out = Data()
        while pending.count >= 2 {
            let length = Data(pending.prefix(2))
            let size = Int(length[0]) | Int(length[1]) << 8
            guard size > 0, size <= HAPSecureChannel.maxChunk else { throw ChannelError.badFrame }
            guard pending.count >= 2 + size + 16 else { break }
            let sealed = Data(pending.dropFirst(2).prefix(size + 16))
            guard let plain = ChaChaPoly.open(sealed, key: readKey, nonce: ChaChaPoly.nonce(readCounter), aad: length) else {
                throw ChannelError.badFrame
            }
            readCounter += 1
            out += plain
            pending = Data(pending.dropFirst(2 + size + 16))
        }
        return out
    }
}
