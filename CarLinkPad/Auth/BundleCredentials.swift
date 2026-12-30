import Foundation
import Security

/// Accessory credentials from the bundled `Credentials` folder: certificate.p7b, leaf.cer (DER) and
/// private.x963 (P-256 key: 04 || X || Y || K). They must be ones Apple issued to you.
struct BundleCredentials: AccessoryCredentials {
    let certificateChain: Data
    private let key: SecKey

    init(bundle: Bundle = .main) throws {
        func load(_ name: String, _ type: String) throws -> Data {
            guard let url = bundle.url(forResource: name, withExtension: type, subdirectory: "Identity"),
                  let data = try? Data(contentsOf: url), !data.isEmpty else { throw AuthError.missingCredential("\(name).\(type)") }
            return data
        }
        certificateChain = try load("certificate", "p7b")
        let leafData = try load("leaf", "cer"), keyData = try load("private", "x963")
        guard let leaf = SecCertificateCreateWithData(nil, leafData as CFData) else {
            throw AuthError.invalidCredential("leaf.cer is not a DER certificate")
        }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                                           kSecAttrKeySizeInBits: 256]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, &error) else {
            throw AuthError.invalidCredential("private.x963: \(error?.takeRetainedValue().localizedDescription ?? "unreadable")")
        }
        guard let certified = SecCertificateCopyKey(leaf).flatMap({ SecKeyCopyExternalRepresentation($0, nil) }),
              let ours = SecKeyCopyPublicKey(key).flatMap({ SecKeyCopyExternalRepresentation($0, nil) }),
              certified == ours else { throw AuthError.invalidCredential("private.x963 does not match leaf.cer") }
        self.key = key
    }

    func sign(digest: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCreateSignature(key, .ecdsaSignatureDigestX962SHA256, digest as CFData, &error) as Data? else {
            throw AuthError.signingFailed(error?.takeRetainedValue().localizedDescription ?? "unknown error")
        }
        guard let raw = rawECDSASignature(fromDER: der) else { throw AuthError.signingFailed("unexpected signature format") }
        return raw
    }
}
