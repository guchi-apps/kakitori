import Foundation
import Security

/// Keychain の1項目。本体アプリとキーボード拡張で共有する。
/// App Group の ID をアクセスグループに使うので、追加の entitlements は要らない。
/// 中身は、ログにも UserDefaults にも残さない。
struct KeychainItem {
    let service: String

    var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "default",
            kSecAttrAccessGroup as String: AppGroup.id,
        ]
    }

    func read() -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound { SharedLog.add("keychain", "読み出し失敗 status=\(status)") }
            return nil
        }
        return data
    }

    /// 保存する（すでにあれば置き換える）。失敗したら OSStatus を返す
    func save(_ data: Data) -> OSStatus {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
    }

    func delete() -> OSStatus {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }
}

/// Claude API のキー。本体アプリが保存し、キーボード拡張が読む
enum APIKeyStore {
    private static let item = KeychainItem(service: "anthropic-api-key")

    static func read() -> String? { item.read().flatMap { String(data: $0, encoding: .utf8) } }

    static func save(_ key: String) -> OSStatus { item.save(Data(key.utf8)) }

    static func delete() -> OSStatus { item.delete() }
}
