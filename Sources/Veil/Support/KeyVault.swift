import Foundation
import Security
import VeilCore

/// Stores channel keys in the macOS Keychain (this device only, never synced
/// to iCloud). Keys are indexed by their key ID.
enum KeyVault {
    private static let service = "Veil channel keys"

    enum VaultError: LocalizedError {
        case status(OSStatus)
        var errorDescription: String? {
            switch self {
            case .status(let s):
                let message = SecCopyErrorMessageString(s, nil) as String? ?? "error \(s)"
                return "Keychain: \(message)"
            }
        }
    }

    static func save(_ key: ChannelKey) throws {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.keyID,
        ]
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = key.raw
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrSynchronizable as String] = false
        item[kSecAttrLabel as String] = "Veil key \(key.keyID)"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.status(status) }
    }

    static func load(keyID: String) -> ChannelKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keyID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? ChannelKey(raw: data)
    }

    /// Whether a key is stored, without reading it (no Keychain prompt).
    static func exists(keyID: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keyID,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    static func delete(keyID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keyID,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
