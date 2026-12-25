import Foundation
import LocalAuthentication
import Security

/// Keep credentials accessible only to the Runner, without interactive prompts by default.
struct RunnerCredential<Value: Codable> {
    enum Failure: Error { case keychain, authorization }

    let service: String
    let label: String
    let id: UUID

    private func query(interactive: Bool) -> [String: Any] {
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            item[kSecUseAuthenticationContext as String] = context
        }
        return item
    }

    func create(_ value: Value, interactive: Bool = false) throws {
        var item = query(interactive: interactive)
        item[kSecAttrLabel as String] = label
        item[kSecValueData as String] = try JSONEncoder().encode(value)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
    }

    func load(interactive: Bool = false) throws -> Value {
        var item = query(interactive: interactive)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var data: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &data)
        if status == errSecInteractionNotAllowed { throw Failure.authorization }
        guard status == errSecSuccess,
              let bytes = data as? Data,
              let credentials = try? JSONDecoder().decode(Value.self, from: bytes)
        else { throw Failure.keychain }
        return credentials
    }

    func remove(interactive: Bool = false) throws {
        let status = SecItemDelete(query(interactive: interactive) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
    }
}
