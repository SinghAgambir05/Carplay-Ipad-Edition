import Foundation
import Security

/// Keeps the receiver's signing key in the Keychain and the public keys of paired senders in UserDefaults.
/// Not thread-safe by design: only the network queue touches the sender list.
final class DevicePairingStore: PairingStore {
    private static let service = "CarLinkPad.identity"
    private let defaults = UserDefaults.standard
    let identifier: String
    let signingSeed: Data

    init() {
        if let saved = defaults.string(forKey: "deviceID") {
            identifier = saved
        } else {
            var bytes = [UInt8](randomBytes(6))
            bytes[0] = bytes[0] & 0xfc | 0x02   // locally administered address, never a real manufacturer's
            identifier = bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
            defaults.set(identifier, forKey: "deviceID")
        }
        signingSeed = DevicePairingStore.loadSeed()
    }

    private static func loadSeed() -> Data {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "ed25519"]
        var result: CFTypeRef?
        let read = query.merging([kSecReturnData: true]) { $1 }
        if SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess, let seed = result as? Data, seed.count == 32 { return seed }
        let seed = randomBytes(32)
        SecItemDelete(query as CFDictionary)
        // If saving fails, this seed still works until the app quits; senders then have to pair again.
        SecItemAdd(query.merging([kSecValueData: seed, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        return seed
    }

    private var controllers: [String: Data] {
        get { return defaults.dictionary(forKey: "controllers") as? [String: Data] ?? [:] }
        set { defaults.set(newValue, forKey: "controllers") }
    }

    func publicKey(forController id: Data) -> Data? { return controllers[id.base64EncodedString()] }
    func save(controller id: Data, publicKey: Data) { controllers[id.base64EncodedString()] = publicKey }
    func forgetAll() { controllers = [:] }
}
