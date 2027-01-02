import Foundation
import Security

/// The Mac this phone belongs to.
nonisolated struct Paired: Codable, Equatable {
    var host: String
    var name: String
    var token: String
    var aiConsentV2: Bool?
    var ticket: String?
    var key: Data?
    var wrappedUnlockKey: Data?
}

/// Keeps the token in the Keychain, on this phone only: never part of a backup. Readable while the phone is locked, as people talk then too.
nonisolated enum Vault {
    private static var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "mac", kSecAttrAccount: "mac"] }

    static func load() -> Paired? {
        var found: CFTypeRef?
        guard SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(Paired.self, from: data)
    }

    /// False if the Keychain refuses.
    static func save(_ paired: Paired) -> Bool {
        clear()
        guard let data = try? JSONEncoder().encode(paired) else { return false }
        let new = item.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }

    /// Updating the wrapped Secure Enclave reference must not delete the pairing on failure.
    static func update(_ paired: Paired) -> Bool {
        guard load()?.token == paired.token, let data = try? JSONEncoder().encode(paired) else { return false }
        return SecItemUpdate(item as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecSuccess
    }

    static func clear() { SecItemDelete(item as CFDictionary) }
}
