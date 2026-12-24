import Foundation
import LocalAuthentication
import Security

/// Keep credentials accessible only to the Runner, without interactive prompts.
struct RunnerCredential<Value: Codable> {
    enum Failure: Error { case keychain }

    let service: String
    let label: String
    let id: UUID

    private var query: [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecUseAuthenticationContext as String: context
        ]
    }

    func create(_ value: Value) throws {
        var item = query
        item[kSecAttrLabel as String] = label
        item[kSecValueData as String] = try JSONEncoder().encode(value)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
    }

    func load() throws -> Value {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var data: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &data) == errSecSuccess,
              let bytes = data as? Data,
              let credentials = try? JSONDecoder().decode(Value.self, from: bytes)
        else { throw Failure.keychain }
        return credentials
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
    }
}
