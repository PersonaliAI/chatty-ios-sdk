import XCTest
@testable import ChattySDK

final class ChattyEnterpriseTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    private func makeClient(
        botId: String = "00000000-0000-4000-8000-000000000042",
        baseURL: String = "https://example.test",
        host: String? = nil,
        visitorToken: String? = nil
    ) -> ChattyClient {
        ChattyClient(
            botId: botId,
            baseURL: baseURL,
            host: host,
            session: MockURLProtocol.makeSession(),
            visitorToken: visitorToken
        )
    }

    private func sseResponse(body: String, url: URL, status: Int = 200) -> (HTTPURLResponse, Data?) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        return (response, Data(body.utf8))
    }

    // MARK: - SSE wire format

    func testSendMessageStreamParsesBackendTypedWireFormat() async throws {
        let sse = """
        : ping

        data: {"type":"token","text":"Hel"}

        data: {"type":"token","text":"lo "}

        data: {"type":"delta","text":"world"}

        data: {"type":"done","reply":"Hello world"}

        data: {"type":"token","text":"ignored-after-done"}

        """
        MockURLProtocol.requestHandler = { request in
            self.sseResponse(body: sse, url: request.url!)
        }

        let stream = try await makeClient().sendMessageStream(sessionId: "ci-1", text: "hi")
        var chunks: [String] = []
        for try await chunk in stream {
            chunks.append(chunk)
        }
        XCTAssertEqual(chunks, ["Hel", "lo ", "world"])
    }

    func testSendMessageStreamEmitsDoneReplyWhenNoPriorTokens() async throws {
        let sse = """
        data: {"type":"done","reply":"Fallback reply"}

        """
        MockURLProtocol.requestHandler = { request in
            self.sseResponse(body: sse, url: request.url!)
        }

        let stream = try await makeClient().sendMessageStream(sessionId: "ci-1", text: "hi")
        var chunks: [String] = []
        for try await chunk in stream {
            chunks.append(chunk)
        }
        XCTAssertEqual(chunks, ["Fallback reply"])
    }

    func testSendMessageStreamHandlesPausedAndLegacyFormat() async throws {
        let pausedSSE = """
        data: {"type":"token","text":"Routing to human"}

        data: {"type":"paused"}

        """
        MockURLProtocol.requestHandler = { request in
            self.sseResponse(body: pausedSSE, url: request.url!)
        }
        let pausedStream = try await makeClient().sendMessageStream(sessionId: "ci-1", text: "agent")
        var pausedChunks: [String] = []
        for try await chunk in pausedStream { pausedChunks.append(chunk) }
        XCTAssertEqual(pausedChunks, ["Routing to human"])

        let legacySSE = """
        data: {"token":"Legacy "}
        data: {"token":"OK"}
        data: {"done":true}
        data: {"token":"never"}
        """
        MockURLProtocol.requestHandler = { request in
            self.sseResponse(body: legacySSE, url: request.url!)
        }
        let legacyStream = try await makeClient().sendMessageStream(sessionId: "ci-1", text: "hi")
        var legacyChunks: [String] = []
        for try await chunk in legacyStream { legacyChunks.append(chunk) }
        XCTAssertEqual(legacyChunks, ["Legacy ", "OK"])
    }

    func testSendMessageStreamThrowsOnErrorEvent() async throws {
        let sse = """
        data: {"type":"error","detail":"upstream interrupted"}

        """
        MockURLProtocol.requestHandler = { request in
            self.sseResponse(body: sse, url: request.url!)
        }

        let stream = try await makeClient().sendMessageStream(sessionId: "ci-1", text: "hi")
        do {
            for try await _ in stream {}
            XCTFail("expected ChattyError.streamError to be thrown")
        } catch let error as ChattyError {
            guard case .streamError(let detail) = error else {
                return XCTFail("expected .streamError, got \(error)")
            }
            XCTAssertEqual(detail, "upstream interrupted")
        }
    }

    // MARK: - Credentialed Identity & X-Chatty-Visitor

    func testIdentifyStoresTokenAndAttachesVisitorHeaderToSubsequentCalls() async throws {
        var requests: [URLRequest] = []
        MockURLProtocol.requestHandler = { request in
            requests.append(request)
            if request.url?.path == "/api/widget/identity" {
                return MockURLProtocol.jsonResponse(status: 200, json: [
                    "visitor_token": "vt-live-abc",
                    "session_id": "ci-9999",
                    "expires_at": "2027-01-01T00:00:00Z",
                ], url: request.url!)
            }
            if request.url?.path == "/api/widget/identity/logout" {
                return MockURLProtocol.jsonResponse(status: 200, json: ["ok": true], url: request.url!)
            }
            return MockURLProtocol.jsonResponse(status: 200, json: ["messages": [], "ai_paused": false], url: request.url!)
        }

        let client = makeClient()
        let identity = try await client.identify(identityToken: "signed-jwt-123")
        XCTAssertEqual(identity.session_id, "ci-9999")
        XCTAssertEqual(identity.visitor_token, "vt-live-abc")
        XCTAssertEqual(client.visitorToken, "vt-live-abc")

        _ = try await client.poll(sessionId: identity.session_id, after: "")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "X-Chatty-Visitor"), "vt-live-abc")

        try await client.logout()
        XCTAssertNil(client.visitorToken)
        XCTAssertEqual(requests.last?.url?.path, "/api/widget/identity/logout")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "X-Chatty-Visitor"), "vt-live-abc")
    }

    // MARK: - Role Mapping (human + agent)

    @MainActor
    func testPollSenderMappingTreatsHumanAndAgentAsAgentRole() {
        XCTAssertEqual(ChattyViewModel.mapPollSenderToRole("human"), .agent)
        XCTAssertEqual(ChattyViewModel.mapPollSenderToRole("HUMAN"), .agent)
        XCTAssertEqual(ChattyViewModel.mapPollSenderToRole("agent"), .agent)
        XCTAssertEqual(ChattyViewModel.mapPollSenderToRole("ai"), .assistant)
        XCTAssertEqual(ChattyViewModel.mapPollSenderToRole("bot"), .assistant)
    }

    // MARK: - Voice, Push, Feedback, CSAT

    func testCreateVoiceTokenSendsRoomNonceAndVoiceLanguage() async throws {
        var capturedBody: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            if let data = request.httpBodyStreamDataForTests() ?? request.httpBody {
                capturedBody = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
            return MockURLProtocol.jsonResponse(status: 200, json: [
                "serverUrl": "wss://livekit.example.test",
                "participantToken": "jwt-lk",
                "roomName": "chatty-room-1",
                "participantName": "Alice",
            ], url: request.url!)
        }

        let token = try await makeClient().createVoiceToken(
            sessionId: "ci-1",
            participantName: "Alice",
            visitorTimezone: "America/New_York",
            roomNonce: "nonce-12345678",
            voiceLanguage: "en-US"
        )

        XCTAssertEqual(token.roomName, "chatty-room-1")
        XCTAssertEqual(capturedBody?["room_nonce"] as? String, "nonce-12345678")
        XCTAssertEqual(capturedBody?["voice_language"] as? String, "en-US")
        XCTAssertEqual(capturedBody?["participant_name"] as? String, "Alice")
        XCTAssertEqual(capturedBody?["visitor_timezone"] as? String, "America/New_York")
    }

    func testVoiceHelpersPushFeedbackAndCsatHitExpectedEndpoints() async throws {
        var visitedPaths: [String] = []
        MockURLProtocol.requestHandler = { request in
            if let path = request.url?.path {
                visitedPaths.append(path)
            }
            if request.url?.path == "/api/widget/voice/config" {
                return MockURLProtocol.jsonResponse(status: 200, json: [
                    "enabled": true,
                    "mode": "realtime",
                    "visualizer": "wave",
                    "max_duration_minutes": 15,
                ], url: request.url!)
            }
            return MockURLProtocol.jsonResponse(status: 200, json: ["ok": true], url: request.url!)
        }

        let client = makeClient(visitorToken: "vt-1")
        let cfg = try await client.getVoiceConfig()
        XCTAssertEqual(cfg.enabled, true)
        XCTAssertEqual(cfg.mode, "realtime")

        try await client.resetVoiceSession(sessionId: "ci-1")
        try await client.keepaliveVoice(sessionId: "ci-1")
        try await client.registerPushToken(token: "apns-token-1", platform: "ios", deviceId: "dev-1", sessionId: "ci-1")
        try await client.submitFeedback(sessionId: "ci-1", rating: "up")
        try await client.submitCsat(sessionId: "ci-1", rating: 5, comment: "Great!")

        XCTAssertEqual(visitedPaths, [
            "/api/widget/voice/config",
            "/api/widget/voice/reset",
            "/api/widget/voice/keepalive",
            "/api/widget/notifications/register",
            "/api/widget/feedback",
            "/api/widget/csat",
        ])
    }

    // MARK: - Theme White-label & ColorScheme

    func testChattyThemeDecodesHideBrandingShowSenderTagAndColorScheme() async throws {
        MockURLProtocol.requestHandler = { request in
            MockURLProtocol.jsonResponse(status: 200, json: [
                "name": "Enterprise Bot",
                "hide_branding": true,
                "show_sender_tag": true,
                "color_scheme": [
                    "header": ["bg": "#112233", "text": "#ffffff"],
                    "launcher": ["bg": "#445566", "text": "#fefefe"],
                ],
            ], url: request.url!)
        }

        let theme = try await makeClient().getTheme()
        XCTAssertEqual(theme.hideBranding, true)
        XCTAssertEqual(theme.showSenderTag, true)
        XCTAssertEqual(theme.colorScheme?.header?.bg, "#112233")
        XCTAssertEqual(theme.colorScheme?.header?.text, "#ffffff")
        XCTAssertEqual(theme.colorScheme?.launcher?.bg, "#445566")
    }

    // MARK: - Invalid URL & Upload Security

    func testInvalidBaseURLThrowsChattyErrorInvalidURL() async {
        let badClient = makeClient(baseURL: "not a valid url")
        do {
            _ = try await badClient.getTheme()
            XCTFail("expected ChattyError.invalidURL")
        } catch let error as ChattyError {
            guard case .invalidURL = error else {
                return XCTFail("expected .invalidURL, got \(error)")
            }
        } catch {
            XCTFail("expected ChattyError.invalidURL, got \(error)")
        }
    }

    func testMultipartHeaderSanitizationStripsCRLFAndQuotes() {
        let dirty = "report\"\r\nX-Injected: bad\n.pdf"
        let clean = ChattyClient.sanitizeMultipartHeaderValue(dirty, fallback: "upload")
        XCTAssertFalse(clean.contains("\r"))
        XCTAssertFalse(clean.contains("\n"))
        XCTAssertFalse(clean.contains("\""))
    }

    // MARK: - Embed WebView & Markdown URL Security

    func testEmbedNavigationPolicyFailsClosedOnUnsafeSchemes() {
        let host = "chatty.personaliai.com"
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "https://chatty.personaliai.com/embed/123"), embedHost: host),
            .allowInWebView
        )
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "https://docs.example.com/help"), embedHost: host),
            .openExternally
        )
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "mailto:support@example.com"), embedHost: host),
            .openExternally
        )
        // Downgraded HTTP on same host must NOT stay in WebView
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "http://chatty.personaliai.com/embed/123"), embedHost: host),
            .openExternally
        )
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "file:///etc/passwd"), embedHost: host),
            .block
        )
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "javascript:alert(1)"), embedHost: host),
            .block
        )
        XCTAssertEqual(
            chattyEvaluateEmbedNavigation(url: URL(string: "data:text/html,<script>alert(1)</script>"), embedHost: host),
            .block
        )
        XCTAssertEqual(chattyEvaluateEmbedNavigation(url: nil, embedHost: host), .block)
    }

    func testBuildEmbedURLRejectsNonHTTPSAndMalformedURLs() {
        XCTAssertNotNil(chattyBuildEmbedURL(botId: "bot-1", baseURL: "https://chatty.personaliai.com"))
        XCTAssertNil(chattyBuildEmbedURL(botId: "bot-1", baseURL: "http://chatty.personaliai.com"))
        XCTAssertNil(chattyBuildEmbedURL(botId: "bot-1", baseURL: "javascript:alert(1)"))
        XCTAssertNil(chattyBuildEmbedURL(botId: "", baseURL: "https://chatty.personaliai.com"))
    }

    func testMarkdownSanitizerStripsUnsafeSchemesAndKeepsSafeLinks() {
        let safe = chattySanitizedMarkdown("[Docs](https://example.com) and [Email](mailto:hi@example.com)")
        let safeLinks = safe.runs.compactMap(\.link)
        XCTAssertEqual(safeLinks.count, 2)

        let unsafe = chattySanitizedMarkdown("[Click](javascript:alert(1)) and [Local](file:///etc/passwd)")
        let unsafeLinks = unsafe.runs.compactMap(\.link)
        XCTAssertTrue(unsafeLinks.isEmpty)
    }

    // MARK: - ViewModel Logout Re-Bootstrap & Mid-Stream Error No-Resend

    @MainActor
    func testViewModelLogoutReBootstrapsAnonymousSessionWithoutWedging() async throws {
        let botId = "00000000-0000-4000-8000-\(UUID().uuidString.prefix(12))"
        let store = ChattySecureStore(inMemory: true)
        var identityCount = 0
        var logoutVisitorHeader: String?

        MockURLProtocol.requestHandler = { request in
            switch request.url?.path {
            case "/api/widget/theme":
                return MockURLProtocol.jsonResponse(status: 200, json: [
                    "name": "Support Bot",
                    "welcome_message": "Welcome!",
                ], url: request.url!)
            case "/api/widget/identity":
                identityCount += 1
                return MockURLProtocol.jsonResponse(status: 200, json: [
                    "visitor_token": "vt-anon-\(identityCount)",
                    "session_id": "ci-anon-\(identityCount)",
                    "expires_at": "2027-01-01T00:00:00Z",
                ], url: request.url!)
            case "/api/widget/identity/logout":
                logoutVisitorHeader = request.value(forHTTPHeaderField: "X-Chatty-Visitor")
                return MockURLProtocol.jsonResponse(status: 200, json: ["ok": true], url: request.url!)
            default:
                return MockURLProtocol.jsonResponse(status: 200, json: [
                    "messages": [],
                    "ai_paused": false,
                ], url: request.url!)
            }
        }

        let client = makeClient(botId: botId)
        let vm = ChattyViewModel(
            botId: botId,
            client: client,
            hostKey: "logout-test",
            pollIntervalSeconds: 60.0,
            store: store
        )
        defer { vm.stopPolling() }

        vm.load()
        for _ in 0..<100 {
            if vm.ready { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.ready)
        XCTAssertEqual(vm.sessionId, "ci-anon-1")
        XCTAssertEqual(client.visitorToken, "vt-anon-1")

        try await vm.logout()

        XCTAssertEqual(logoutVisitorHeader, "vt-anon-1")
        XCTAssertTrue(vm.ready)
        XCTAssertEqual(vm.sessionId, "ci-anon-2", "logout() must immediately re-bootstrap an anonymous ci- session")
        XCTAssertEqual(client.visitorToken, "vt-anon-2")
        XCTAssertEqual(ChattySession.getSessionId(botId: botId, hostKey: "logout-test", store: store), "ci-anon-2")
        XCTAssertEqual(ChattySession.getVisitorToken(botId: botId, hostKey: "logout-test", store: store), "vt-anon-2")
        XCTAssertEqual(vm.messages.map(\.text), ["Welcome!"])
    }

    @MainActor
    func testSendTextStreamDoesNotFallbackToNonStreamingOnMidStreamServerError() async throws {
        let botId = "00000000-0000-4000-8000-\(UUID().uuidString.prefix(12))"
        let store = ChattySecureStore(inMemory: true)
        ChattySession.saveSessionId("ci-stream-err", botId: botId, hostKey: "err-test", store: store)
        ChattySession.saveVisitorToken("vt-stream-err", botId: botId, hostKey: "err-test", store: store)

        var visitedPaths: [String] = []
        let midStreamErrorSSE = """
        data: {"type":"token","text":"Partial "}

        data: {"type":"error","detail":"upstream model interrupted"}

        """

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            visitedPaths.append(path)
            if path == "/api/widget/chat/stream" {
                return self.sseResponse(body: midStreamErrorSSE, url: request.url!)
            }
            return MockURLProtocol.jsonResponse(status: 200, json: [
                "reply": "SHOULD NOT BE CALLED",
                "session_id": "ci-stream-err",
            ], url: request.url!)
        }

        let client = makeClient(botId: botId, visitorToken: "vt-stream-err")
        let vm = ChattyViewModel(
            botId: botId,
            client: client,
            hostKey: "err-test",
            pollIntervalSeconds: 60.0,
            store: store
        )

        vm.sendTextStream("Hello there")
        for _ in 0..<100 {
            if !vm.sending { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertFalse(vm.sending)
        XCTAssertEqual(visitedPaths, ["/api/widget/chat/stream"], "mid-stream server error must NOT fall back to POST /api/widget/chat")
        XCTAssertTrue(vm.error?.contains("upstream model interrupted") == true)
        XCTAssertEqual(vm.messages.count, 1)
        XCTAssertEqual(vm.messages.first?.role, .user)
        XCTAssertEqual(vm.messages.first?.text, "Hello there")
    }
}

private extension URLRequest {
    func httpBodyStreamDataForTests() -> Data? {
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data.isEmpty ? nil : data
    }
}
