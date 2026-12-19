import Foundation
import Security
import VersaillesCore
import VersaillesPlatform

/// A `SecretStore` backed by the macOS data-protection keychain.
///
/// The store uses one service namespace and the stable `SecretRef.name` as account. It never writes
/// secret values to logs or errors. In SSH/background sessions Keychain operations can fail with
/// `errSecInteractionNotAllowed`; callers should degrade rather than retry in a loop.
public struct KeychainSecretStore: SecretStore, Sendable {
    public let service: String
    /// Optional keychain access group required by a signed app using the data-protection keychain.
    public let accessGroup: String?

    public init(service: String = "dev.versailles.secrets", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        var query = baseQuery(for: ref)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            // The frozen SecretStore contract has no corruption diagnostic. Empty or non-UTF-8
            // keychain payloads are therefore treated as absent rather than exposed as secrets.
            guard let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
                return nil
            }
            return Secret(value)
        case errSecItemNotFound:
            return nil
        default:
            throw Self.keychainError("read", status: status)
        }
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        let data = Data(secret.reveal().utf8)
        let query = baseQuery(for: ref)
        let update = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)

        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw Self.keychainError("write", status: addStatus)
            }
        default:
            throw Self.keychainError("write", status: updateStatus)
        }
    }

    public func removeSecret(for ref: SecretRef) async throws {
        let status = SecItemDelete(baseQuery(for: ref) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.keychainError("delete", status: status)
        }
    }

    private func baseQuery(for ref: SecretRef) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: ref.name,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    static func keychainError(_ operation: String, status: OSStatus) -> VersaillesError {
        // OSStatus is safe diagnostic metadata; it does not contain the secret or keychain item data.
        .system(operation: "keychain.\(operation)", code: status)
    }
}
