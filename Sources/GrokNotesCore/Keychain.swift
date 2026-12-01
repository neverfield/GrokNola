import Foundation
import Security

#if !GROKNOLA_DEMO
public enum Keychain {
    /// The bundle ID before com.neverfield.groknola. Kept: the API key, Google sign-in, and vault key live under it.
    private static let service = "dev.local.groknotes"

    public static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        #if os(iOS) || os(watchOS)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        SecItemAdd(add as CFDictionary, nil)
    }

    public struct Failure: LocalizedError {
        public let status: OSStatus

        public init(status: OSStatus) {
            self.status = status
        }

        public var errorDescription: String? {
            #if os(macOS)
            let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "unknown"
            return "Keychain error \(status): \(detail)"
            #else
            return "Keychain error \(status)"
            #endif
        }
    }

    /// Raw bytes for `account`. Nil only when there is no such item; a denied prompt or locked Keychain throws.
    public static func data(for account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return data
    }

    /// Adds a new item readable only on this device after first unlock. Never replaces an existing one.
    public static func add(_ data: Data, for account: String) throws {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// Removes the item for `account`, if there is one.
    public static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
#else
/// Demo builds keep secrets in memory so the real Keychain is never touched or prompted.
public enum Keychain {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var items: [String: Data] = [:]

    public struct Failure: LocalizedError {
        public let status: OSStatus

        public init(status: OSStatus) {
            self.status = status
        }

        public var errorDescription: String? { "Demo Keychain error \(status)" }
    }

    public static func get(_ account: String) -> String? {
        lock.withLock { items[account] }.flatMap { String(data: $0, encoding: .utf8) }
    }

    public static func set(_ value: String, for account: String) {
        lock.withLock { items[account] = value.isEmpty ? nil : Data(value.utf8) }
    }

    public static func data(for account: String) throws -> Data? {
        lock.withLock { items[account] }
    }

    public static func add(_ data: Data, for account: String) throws {
        lock.withLock {
            if items[account] == nil { items[account] = data }
        }
    }

    public static func delete(_ account: String) {
        lock.withLock { items[account] = nil }
    }
}
#endif
