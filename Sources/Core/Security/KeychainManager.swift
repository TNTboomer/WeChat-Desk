import Foundation
import Security

public protocol SecretStoring: Sendable {
    func get(account: String) -> String?
    func set(account: String, value: String) throws
    func delete(account: String)
}

/// L1 Secret storage backed strictly by macOS Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
/// Never writes encryption keys or raw vault master keys to plaintext JSON files.
public final class KeychainManager: SecretStoring, @unchecked Sendable {
    public let service: String

    public init(service: String = "org.wechatdesk.vault") {
        self.service = service
    }

    public static func generateRawKeyHex(bytes: Int = 32) -> String {
        var buf = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &buf)
        return buf.map { String(format: "%02x", $0) }.joined()
    }

    public func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func set(account: String, value: String) throws {
        guard let data = value.data(using: .utf8) else { return }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            for (k, v) in attrs { addQuery[k] = v }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess { return }
            throw NSError(domain: "KeychainManager", code: Int(addStatus), userInfo: [NSLocalizedDescriptionKey: "钥匙串写入失败 (\(addStatus))"])
        }
        throw NSError(domain: "KeychainManager", code: Int(updateStatus), userInfo: [NSLocalizedDescriptionKey: "钥匙串更新失败 (\(updateStatus))"])
    }

    public func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Retrieves the persistent 64-hex raw SQLCipher key for `vault_master`, or creates one on first run.
    public func getOrCreateVaultKeyHex(account: String = "vault_master_key_v2") throws -> String {
        if let existing = get(account: account), existing.count == 64 {
            return existing
        }
        let fresh = Self.generateRawKeyHex(bytes: 32)
        try set(account: account, value: fresh)
        return fresh
    }
}

/// In-memory secret store for deterministic unit tests (never touches the user's real Keychain).
public final class MemorySecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func get(account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[account]
    }

    public func set(account: String, value: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[account] = value
    }

    public func delete(account: String) {
        lock.lock(); defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}
