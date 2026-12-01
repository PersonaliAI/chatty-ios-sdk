import Foundation
import Security

/// Keychain-backed key-value store for sensitive Chatty SDK credentials
/// (visitor tokens and session IDs), using
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
///
/// Automatically falls back to an in-memory dictionary when running in
/// hostless unit-test environments (e.g. `swift test`) where Keychain
/// entitlements are unavailable, or when initialized with `inMemory: true`.
public final class ChattySecureStore: @unchecked Sendable {
    public static let shared = ChattySecureStore()

    private let service: String
    private let inMemoryOnly: Bool
    private let lock = NSLock()
    private var memoryFallback: [String: String] = [:]

    public init(service: String = "com.personaliai.chatty.sdk", inMemory: Bool = false) {
        self.service = service
        self.inMemoryOnly = inMemory
    }

    public func get(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        if inMemoryOnly {
            return memoryFallback[key]
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) {
            return value
        }
        return memoryFallback[key]
    }

    public func set(_ value: String, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }

        if inMemoryOnly {
            memoryFallback[key] = value
            return
        }

        let data = Data(value.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        var status = SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }

        if status == errSecSuccess {
            memoryFallback.removeValue(forKey: key)
        } else {
            // Hostless test runners / environments without Keychain access
            // fall back cleanly to in-memory storage instead of losing state.
            memoryFallback[key] = value
        }
    }

    public func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }

        memoryFallback.removeValue(forKey: key)
        guard !inMemoryOnly else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }

    internal func clearInMemory() {
        lock.lock()
        defer { lock.unlock() }
        memoryFallback.removeAll()
    }
}
