import Foundation

enum AuthError: Error, Equatable, CustomStringConvertible {
    case missingCredential(String)
    case invalidCredential(String)
    case malformedMessage
    case unexpectedMessage(UInt16)
    case signingFailed(String)
    case unsupported(String)

    var description: String {
        switch self {
        case .missingCredential(let file): return "Missing \(file) in the app bundle"
        case .invalidCredential(let why): return "Invalid credential: \(why)"
        case .malformedMessage: return "Malformed authentication message"
        case .unexpectedMessage(let id): return String(format: "Unexpected iAP2 message 0x%04X", id)
        case .signingFailed(let why): return "Signing failed: \(why)"
        case .unsupported(let what): return "\(what) is not supported"
        }
    }
}

/// Answers a peer's accessory-authentication challenge. Swap the implementation to change scheme or key storage.
protocol AccessoryAuthenticator: AnyObject {
    var isAuthenticated: Bool { get }
    /// Consumes one message from the peer and returns the reply, or nil if none is due.
    func handle(_ message: Data) throws -> Data?
}

/// Holds the accessory certificate and signs with the matching key: a bundled key, or a licensed MFi chip.
protocol AccessoryCredentials {
    var certificateChain: Data { get }
    /// Signs a 32-byte digest and returns raw r || s (64 bytes).
    func sign(digest: Data) throws -> Data
}

/// iAP2 control-session message: 0x4040, total length, message ID, then [length, id, value] parameters. Big-endian.
struct IAP2Message: Equatable {
    var id: UInt16
    var parameters: [UInt16: Data]

    init(id: UInt16, parameters: [UInt16: Data] = [:]) {
        self.id = id
        self.parameters = parameters
    }

    init(_ data: Data) throws {
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { return Int(b[i]) << 8 | Int(b[i + 1]) }
        guard b.count >= 6, u16(0) == 0x4040, u16(2) == b.count else { throw AuthError.malformedMessage }
        id = UInt16(u16(4))
        parameters = [:]
        var i = 6
        while i < b.count {
            guard i + 4 <= b.count, u16(i) >= 4, i + u16(i) <= b.count else { throw AuthError.malformedMessage }
            parameters[UInt16(u16(i + 2))] = Data(b[(i + 4)..<(i + u16(i))])
            i += u16(i)
        }
    }

    /// Throws when a value is too large for the 16-bit length fields.
    func encoded() throws -> Data {
        func u16(_ v: Int) -> Data { return Data([UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]) }
        var body = Data()
        for (key, value) in parameters.sorted(by: { $0.key < $1.key }) {
            guard value.count + 4 <= 0xffff else { throw AuthError.malformedMessage }
            body += u16(value.count + 4) + u16(Int(key)) + value
        }
        guard body.count + 6 <= 0xffff else { throw AuthError.malformedMessage }
        return u16(0x4040) + u16(body.count + 6) + u16(Int(id)) + body
    }
}

/// iAP2 accessory authentication: hand over the certificate, then sign the peer's challenge.
final class IAP2Authenticator: AccessoryAuthenticator {
    enum MessageID {
        static let requestCertificate: UInt16 = 0xAA00
        static let certificate: UInt16 = 0xAA01
        static let requestChallengeResponse: UInt16 = 0xAA02
        static let challengeResponse: UInt16 = 0xAA03
        static let failed: UInt16 = 0xAA04
        static let succeeded: UInt16 = 0xAA05
    }
    private let credentials: AccessoryCredentials
    private(set) var isAuthenticated = false

    init(credentials: AccessoryCredentials) { self.credentials = credentials }

    func handle(_ message: Data) throws -> Data? {
        let request = try IAP2Message(message)
        switch request.id {
        case MessageID.requestCertificate:
            isAuthenticated = false
            return try IAP2Message(id: MessageID.certificate, parameters: [0: credentials.certificateChain]).encoded()
        case MessageID.requestChallengeResponse:
            guard let challenge = request.parameters[0], challenge.count == 32 else { throw AuthError.malformedMessage }
            return try IAP2Message(id: MessageID.challengeResponse, parameters: [0: credentials.sign(digest: challenge)]).encoded()
        case MessageID.succeeded:
            isAuthenticated = true
            return nil
        case MessageID.failed:
            isAuthenticated = false
            throw AuthError.signingFailed("the peer rejected this accessory's certificate or signature")
        default:
            throw AuthError.unexpectedMessage(request.id)
        }
    }
}

/// Converts an ASN.1 DER ECDSA signature (what Security.framework produces) to fixed-width r || s.
func rawECDSASignature(fromDER der: Data) -> Data? {
    let b = [UInt8](der)
    guard b.count >= 8, b[0] == 0x30, Int(b[1]) == b.count - 2 else { return nil }
    var i = 2
    var out = Data()
    for _ in 0..<2 {
        guard i + 2 <= b.count, b[i] == 0x02, i + 2 + Int(b[i + 1]) <= b.count else { return nil }
        let value = Data(b[(i + 2)..<(i + 2 + Int(b[i + 1]))].drop { $0 == 0 })
        guard value.count <= 32 else { return nil }
        out += Data(count: 32 - value.count) + value
        i += 2 + Int(b[i + 1])
    }
    return i == b.count ? out : nil
}
