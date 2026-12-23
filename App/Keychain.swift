import Foundation
#if os(iOS)
import Security
#endif

protocol SecretStore {
    func load() -> String?
    func save(_ value: String) throws
    func delete() throws
}


struct KeychainSecretStore: SecretStore {
    #if os(iOS)
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.folio.alphaxiv",
         kSecAttrAccount as String: "mcp-api-key",
         kSecAttrSynchronizable as String: false]
    }

    func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ value: String) throws {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return try delete() }
        let attributes: [String: Any] = [kSecValueData as String: Data(key.utf8),
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AlphaXivError.keychain }
        } else if status != errSecSuccess { throw AlphaXivError.keychain }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AlphaXivError.keychain }
    }
    #else
    // The macOS companion never reads or writes a real key.
    func load() -> String? { nil }
    func save(_ value: String) throws { throw AlphaXivError.keychain }
    func delete() throws { throw AlphaXivError.keychain }
    #endif
}
