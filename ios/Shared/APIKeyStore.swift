import Foundation
import Security

/// Claude API のキー。本体アプリが保存し、キーボード拡張が読む。
/// App Group の ID を Keychain のアクセスグループに使うので、追加の entitlements は要らない。
/// キーそのものは、ログにも UserDefaults にも残さない。
enum APIKeyStore {
    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "anthropic-api-key",
            kSecAttrAccount as String: "default",
            kSecAttrAccessGroup as String: AppGroup.id,
        ]
    }

    static func read() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound { SharedLog.add("keychain", "読み出し失敗 status=\(status)") }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// 保存する（すでにあれば置き換える）。失敗したら OSStatus を返す
    static func save(_ key: String) -> OSStatus {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
    }

    static func delete() -> OSStatus {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }
}
