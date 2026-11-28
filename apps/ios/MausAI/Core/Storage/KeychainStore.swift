import Foundation
import Security

/// Tiny typed wrapper around kSecClassGenericPassword.
/// All MAUS AI credentials (server URL + token pair) live here — never in
/// UserDefaults or any plist.
enum KeychainStore {
    enum Key: String, CaseIterable {
        case serverURL
        case accessToken
        case refreshToken
        case deviceID
        case pairingTag
    }

    private static let service = "app.maus.ai"

    static func string(for key: Key) -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for key: Key) {
        guard let value, !value.isEmpty else {
            delete(key)
            return
        }
        let data = Data(value.utf8)
        var query = baseQuery(for: key)
        let attributesToUpdate: [String: Any] = [kSecValueData as String: data]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemDelete(query as CFDictionary) // defensive: avoid duplicates after keychain restore edge cases
            SecItemAdd(query as CFDictionary, nil)
        }
    }

    static func delete(_ key: Key) {
        SecItemDelete(baseQuery(for: key) as CFDictionary)
    }

    static func removeAll() {
        for key in Key.allCases { delete(key) }
    }

    private static func baseQuery(for key: Key) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
    }
}
