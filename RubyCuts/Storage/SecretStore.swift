import Foundation
import Security

/// One synchronizable generic password per name. The app and widget share an explicit Keychain access group.
nonisolated struct SecretStore: Sendable {
    let service: String
    let synchronizable: Bool
    static let shared = SecretStore(service: "RubyCuts.Secrets", synchronizable: true)

    enum Failure: LocalizedError {
        case invalidName
        case emptyValue
        case unexpectedData
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalidName: "Enter a name without leading or trailing whitespace."
            case .emptyValue: "Enter a nonempty secret."
            case .unexpectedData: "The Keychain returned unreadable data."
            case .keychain(errSecInteractionNotAllowed):
                "Keychain access is unavailable. Unlock your device and try again."
            case .keychain(errSecMissingEntitlement):
                "RubyCuts lacks access to its shared Keychain group. Check app signing and provisioning."
            case .keychain(errSecDuplicateItem):
                "A secret with that name already exists. Choose Replace to change it."
            case .keychain(let status): "Keychain operation failed (\(status))."
            }
        }
    }

    /// Builds the same scoped query for every operation, including updates and deletion.
    func query() throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SecretsAccessGroup") as? String,
            !group.isEmpty
        else {
            throw Failure.keychain(errSecMissingEntitlement)
        }
        return [
            kSecAttrAccessGroup as String: group,
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: synchronizable,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private func item(_ name: String) throws -> [String: Any] {
        guard !name.isEmpty, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.contains("\0")
        else {
            throw Failure.invalidName
        }
        var attributes = try query()
        attributes[kSecAttrAccount as String] = name
        return attributes
    }

    /// Lists names without fetching secret values.
    func names() throws -> [String] {
        var request = try query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let items = result as? [[String: Any]] else { throw Failure.unexpectedData }
        return try items.map { attributes in
            guard let name = attributes[kSecAttrAccount as String] as? String else {
                throw Failure.unexpectedData
            }
            return name
        }.sorted()
    }

    /// Returns nil only when the item is missing.
    func read(_ name: String) throws -> String? {
        var request = try item(name)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw Failure.unexpectedData
        }
        return value
    }

    /// Adds a value or updates an existing item when replacement is allowed.
    func save(_ value: String, as name: String, replacing: Bool = true) throws {
        var attributes = try item(name)
        guard !value.isEmpty else { throw Failure.emptyValue }
        let data = Data(value.utf8)
        let match = attributes
        // Widgets and Shortcuts can run while the device is locked.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attributes[kSecValueData as String] = data
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem && replacing {
            status = SecItemUpdate(
                match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    /// Removes a secret from the Keychain, including synced copies. Missing items are harmless.
    func delete(_ name: String) throws {
        let status = SecItemDelete(try item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure.keychain(status)
        }
    }
}
