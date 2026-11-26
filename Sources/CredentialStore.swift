import Foundation
import Security

struct CredentialStore {
    let service: String

    init(service: String = "app.openaiinferencemeter.mac") {
        self.service = service
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "OpenAI Admin API key",
            kSecAttrSynchronizable as String: false
        ]
    }

    func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw KeychainError(action: "read")
        }
        return key
    }

    func save(_ key: String) throws {
        let attributes = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw KeychainError(action: "save")
            }
        } else if status != errSecSuccess {
            throw KeychainError(action: "save")
        }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(action: "remove")
        }
    }
}

private struct KeychainError: LocalizedError {
    let action: String

    var errorDescription: String? {
        "Could not \(action) the Admin API key in macOS Keychain."
    }
}
