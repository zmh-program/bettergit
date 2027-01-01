import Foundation
import Security

protocol Keyring: Sendable {
    func read() throws -> String?
    func write(_ value: String?) throws
}

struct Vault: Keyring {
    private struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            status == errSecInteractionNotAllowed
                ? "Unlock this iPhone and try again."
                : "The Keychain reported error \(status). Restart this iPhone and try again."
        }
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "local.bettergit.pocket") + ".github",
            kSecAttrAccount as String: "github.com",
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let bytes = result as? Data, let token = String(data: bytes, encoding: .utf8), !token.isEmpty else {
            throw Failure(status: errSecDecode)
        }
        return token
    }

    func write(_ token: String?) throws {
        let request = query
        guard let token else {
            let status = SecItemDelete(request as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        guard !token.isEmpty else { throw Failure(status: errSecParam) }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        // Updating in place preserves the old token if Keychain refuses the replacement.
        var status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = request.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
