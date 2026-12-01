import Foundation

/// Persists per-bot Chatty session IDs and credentialed visitor tokens in the
/// iOS/macOS Keychain via `ChattySecureStore`, transparently migrating any
/// legacy `UserDefaults` session IDs on first read.
public enum ChattySession {
    private static func sessionKey(botId: String, hostKey: String) -> String {
        "chatty_sid_\(botId)_\(hostKey)"
    }

    private static func visitorTokenKey(botId: String, hostKey: String) -> String {
        "chatty_vt_\(botId)_\(hostKey)"
    }

    public static func getSessionId(botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) -> String? {
        let key = sessionKey(botId: botId, hostKey: hostKey)
        if let existing = store.get(key), !existing.isEmpty {
            return existing
        }
        // One-time migration from legacy UserDefaults storage.
        if let legacy = UserDefaults.standard.string(forKey: key), !legacy.isEmpty {
            store.set(legacy, forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
            return legacy
        }
        return nil
    }

    public static func getOrCreateSessionId(botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) -> String {
        if let existing = getSessionId(botId: botId, hostKey: hostKey, store: store) {
            return existing
        }
        return newSession(botId: botId, hostKey: hostKey, store: store)
    }

    /// Persists a server-issued session ID (e.g. a `ci-...` credentialed session
    /// returned by `POST /api/widget/identity`).
    public static func saveSessionId(_ sessionId: String, botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) {
        let key = sessionKey(botId: botId, hostKey: hostKey)
        store.set(sessionId, forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Overwrites the stored session id with a fresh one — used by the "clear chat" action.
    public static func newSession(botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) -> String {
        let key = sessionKey(botId: botId, hostKey: hostKey)
        let sid = "v-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        store.set(sid, forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        return sid
    }

    public static func getVisitorToken(botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) -> String? {
        let key = visitorTokenKey(botId: botId, hostKey: hostKey)
        guard let token = store.get(key), !token.isEmpty else { return nil }
        return token
    }

    public static func saveVisitorToken(_ token: String, botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) {
        let key = visitorTokenKey(botId: botId, hostKey: hostKey)
        store.set(token, forKey: key)
    }

    public static func clearVisitorToken(botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) {
        let key = visitorTokenKey(botId: botId, hostKey: hostKey)
        store.remove(key)
    }

    /// Removes both the stored session ID and visitor token from secure storage
    /// (and any legacy `UserDefaults` key).
    public static func clearSession(botId: String, hostKey: String = "app", store: ChattySecureStore = .shared) {
        let sidKey = sessionKey(botId: botId, hostKey: hostKey)
        store.remove(sidKey)
        UserDefaults.standard.removeObject(forKey: sidKey)
        clearVisitorToken(botId: botId, hostKey: hostKey, store: store)
    }
}
