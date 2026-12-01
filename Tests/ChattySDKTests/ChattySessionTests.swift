import XCTest
@testable import ChattySDK

final class ChattySessionTests: XCTestCase {
    // Use a unique botId per test run so we never collide with real app data
    // or with other tests sharing storage.
    private var botId = ""

    override func setUp() {
        super.setUp()
        botId = "test-bot-\(UUID().uuidString)"
    }

    override func tearDown() {
        ChattySession.clearSession(botId: botId, hostKey: "app")
        ChattySession.clearSession(botId: botId, hostKey: "custom")
        super.tearDown()
    }

    func testGetOrCreateSessionIdCreatesAndPersists() {
        let first = ChattySession.getOrCreateSessionId(botId: botId)
        XCTAssertTrue(first.hasPrefix("v-"))

        let second = ChattySession.getOrCreateSessionId(botId: botId)
        XCTAssertEqual(first, second, "a second call should return the persisted id, not mint a new one")
    }

    func testGetOrCreateSessionIdIsScopedByHostKey() {
        let appSession = ChattySession.getOrCreateSessionId(botId: botId, hostKey: "app")
        let customSession = ChattySession.getOrCreateSessionId(botId: botId, hostKey: "custom")
        XCTAssertNotEqual(appSession, customSession)
    }

    func testNewSessionOverwritesExistingId() {
        let original = ChattySession.getOrCreateSessionId(botId: botId)
        let refreshed = ChattySession.newSession(botId: botId)
        XCTAssertNotEqual(original, refreshed)

        // getOrCreate should now see the refreshed id, not the original.
        let fetched = ChattySession.getOrCreateSessionId(botId: botId)
        XCTAssertEqual(fetched, refreshed)
    }

    func testSessionIdHasNoHyphensAfterPrefix() {
        // newSession strips hyphens from the UUID before appending it to "v-".
        let sid = ChattySession.newSession(botId: botId)
        let suffix = sid.dropFirst(2) // drop "v-"
        XCTAssertFalse(suffix.contains("-"))
        XCTAssertEqual(String(suffix), suffix.lowercased())
    }

    func testSecureStoreMigratesLegacyUserDefaultsSession() {
        let store = ChattySecureStore(inMemory: true)
        let legacyKey = "chatty_sid_\(botId)_app"
        UserDefaults.standard.set("v-legacy123", forKey: legacyKey)

        let migrated = ChattySession.getOrCreateSessionId(botId: botId, store: store)
        XCTAssertEqual(migrated, "v-legacy123")
        XCTAssertNil(UserDefaults.standard.string(forKey: legacyKey))
        XCTAssertEqual(store.get(legacyKey), "v-legacy123")
    }

    func testVisitorTokenPersistsAndClearsInSecureStore() {
        let store = ChattySecureStore(inMemory: true)
        XCTAssertNil(ChattySession.getVisitorToken(botId: botId, store: store))

        ChattySession.saveVisitorToken("vt-secret-token", botId: botId, store: store)
        ChattySession.saveSessionId("ci-1234", botId: botId, store: store)

        XCTAssertEqual(ChattySession.getVisitorToken(botId: botId, store: store), "vt-secret-token")
        XCTAssertEqual(ChattySession.getSessionId(botId: botId, store: store), "ci-1234")

        ChattySession.clearSession(botId: botId, store: store)
        XCTAssertNil(ChattySession.getVisitorToken(botId: botId, store: store))
        XCTAssertNil(ChattySession.getSessionId(botId: botId, store: store))
    }
}
