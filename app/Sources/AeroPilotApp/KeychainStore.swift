import Foundation
import Security

/// Stores and retrieves provider API keys securely in the macOS Login Keychain.
enum KeychainStore {
    private static let service = "in.thesuman.aeropilot.apikeys"

    static func save(apiKey: String, for provider: String) {
        let account = provider.lowercased()
        delete(for: account)
        guard !apiKey.isEmpty, let data = apiKey.data(using: .utf8) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load(for provider: String) -> String {
        let account = provider.lowercased()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)
        else { return "" }
        return value
    }

    static func delete(for provider: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.lowercased()
        ]
        SecItemDelete(query as CFDictionary)
    }
}
