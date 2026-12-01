import Foundation

public let chattyDefaultBaseURL = "https://api.chatty.personaliai.com"

/// One section's optional bg/text/icon hex overrides — mirrors
/// `WidgetColorScheme` on web and Android.
public struct ChattySectionColors: Decodable, Equatable {
    public let bg: String?
    public let text: String?
    public let icon: String?

    public init(bg: String? = nil, text: String? = nil, icon: String? = nil) {
        self.bg = bg
        self.text = text
        self.icon = icon
    }
}

/// Per-element color overrides set via the dashboard's widget customizer.
public struct ChattyColorScheme: Decodable, Equatable {
    public let header: ChattySectionColors?
    public let botBubble: ChattySectionColors?
    public let userBubble: ChattySectionColors?
    public let inputBar: ChattySectionColors?
    public let sendBtn: ChattySectionColors?
    public let launcher: ChattySectionColors?

    public init(
        header: ChattySectionColors? = nil,
        botBubble: ChattySectionColors? = nil,
        userBubble: ChattySectionColors? = nil,
        inputBar: ChattySectionColors? = nil,
        sendBtn: ChattySectionColors? = nil,
        launcher: ChattySectionColors? = nil
    ) {
        self.header = header
        self.botBubble = botBubble
        self.userBubble = userBubble
        self.inputBar = inputBar
        self.sendBtn = sendBtn
        self.launcher = launcher
    }
}

public struct ChattyTheme: Decodable {
    public let name: String?
    public let primary_color: String?
    public let widget_style: String?
    public let logo_url: String?
    public let welcome_message: String?
    public let send_button_style: String?
    public let conversation_starters: [String]?
    public let teaser_message: String?
    public let avatar_icon: String?
    public let avatar_url: String?
    public let voice_enabled: Bool?
    public let colorScheme: ChattyColorScheme?
    public let hideBranding: Bool?
    public let showSenderTag: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case primary_color
        case widget_style
        case logo_url
        case welcome_message
        case send_button_style
        case conversation_starters
        case teaser_message
        case avatar_icon
        case avatar_url
        case voice_enabled
        case colorScheme = "color_scheme"
        case hideBranding = "hide_branding"
        case showSenderTag = "show_sender_tag"
    }
}

public struct ChattyIdentityResponse: Decodable, Equatable {
    public let visitor_token: String
    public let session_id: String
    public let expires_at: String?

    public var visitorToken: String { visitor_token }
    public var sessionId: String { session_id }
    public var expiresAt: String? { expires_at }
}

public struct ChattyVoiceToken: Decodable, Equatable {
    public let serverUrl: String
    public let participantToken: String
    public let roomName: String
    public let participantName: String
}

public struct ChattyVoiceConfig: Decodable, Equatable {
    public let welcome_message: String?
    public let enabled: Bool?
    public let mode: String?
    public let expression_enabled: Bool?
    public let visualizer: String?
    public let agent_name: String?
    public let stt_language: String?
    public let max_duration_minutes: Int?
}

public struct ChattyChatResponse: Decodable {
    public let reply: String
    public let session_id: String
    public let ai_paused: Bool?
    public let file_url: String?
    public let file_type: String?
}

public struct ChattyPollMessage: Decodable {
    public let content: String
    public let created_at: String
    public let sender: String
    public let sender_name: String?
    public let sender_avatar: String?

    public init(content: String, created_at: String, sender: String, sender_name: String? = nil, sender_avatar: String? = nil) {
        self.content = content
        self.created_at = created_at
        self.sender = sender
        self.sender_name = sender_name
        self.sender_avatar = sender_avatar
    }
}

public struct ChattyPollResponse: Decodable {
    public let messages: [ChattyPollMessage]
    public let ai_paused: Bool?
}

public enum ChattyError: Error, LocalizedError {
    case rateLimited
    case domainNotAllowed
    case invalidURL
    case fileTooLarge(maxBytes: Int)
    case streamError(String)
    case http(Int)
    case decoding(Error)

    public var errorDescription: String? {
        switch self {
        // The backend can't cryptographically verify a native app's identity
        // the way it verifies a browser's Referer for the web widget, so a
        // bot with allowed_domains configured always rate-limits mobile SDK
        // traffic at the stricter "unverified" tier (5 msgs/120s per bot+IP)
        // rather than the normal tier (30 msgs/60s) — it does NOT reject on
        // a mismatched `host`. The `host` field this client sends is
        // advisory only; the backend doesn't trust it.
        case .rateLimited: return "Chatty: rate limit exceeded — 30 msgs/60s normally, or 5 msgs/120s per bot+IP if allowed_domains is set (mobile traffic always gets this stricter tier)"
        // Kept for forward-compatibility — the current backend never
        // returns 403 for domain/origin reasons on these endpoints, but
        // this stays wired up in case that changes.
        case .domainNotAllowed: return "Chatty: request rejected (403)"
        case .invalidURL: return "Chatty: invalid URL"
        case .fileTooLarge(let maxBytes): return "Chatty: file exceeds maximum allowed size of \(maxBytes / (1024 * 1024))MB"
        case .streamError(let detail): return "Chatty stream error: \(detail)"
        case .http(let code): return "Chatty request failed: \(code)"
        case .decoding(let err): return "Chatty decoding error: \(err.localizedDescription)"
        }
    }
}

/// Thin HTTP client for the Chatty widget API (`/api/widget/*`).
/// Supports credentialed visitor sessions (`POST /api/widget/identity`) via the
/// `X-Chatty-Visitor` header, SSE token streaming, media/audio uploads, voice
/// tokens, push registration, feedback, and CSAT.
public final class ChattyClient {
    public static let maxMediaUploadBytes = 20 * 1024 * 1024
    public static let maxAudioUploadBytes = 10 * 1024 * 1024

    private let botId: String
    private let baseURL: String
    private let host: String?
    private let session: URLSession
    private let tokenLock = NSLock()
    private var _visitorToken: String?

    /// Current credentialed visitor token attached via `X-Chatty-Visitor`.
    public var visitorToken: String? {
        get {
            tokenLock.lock()
            defer { tokenLock.unlock() }
            return _visitorToken
        }
        set {
            tokenLock.lock()
            defer { tokenLock.unlock() }
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            _visitorToken = (trimmed?.isEmpty == false) ? trimmed : nil
        }
    }

    // .shared's default timeoutIntervalForRequest (60s) can be too tight for this API — a
    // chat reply can involve RAG retrieval, a scheduling tool-calling round trip (availability
    // check, booking, notification side effects), and a Gemini model-fallback retry chain on
    // the backend before the first byte comes back. Widened explicitly so this doesn't depend
    // on whatever the platform default happens to be.
    // Must be at least as visible as the public init's default argument that references it —
    // Swift resolves default-value expressions at the call site, including calls from other
    // modules, so `private`/`internal` here fails to build for anyone importing this package.
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config)
    }()

    public init(
        botId: String,
        baseURL: String = chattyDefaultBaseURL,
        host: String? = nil,
        session: URLSession = ChattyClient.defaultSession,
        visitorToken: String? = nil
    ) {
        self.botId = botId
        self.baseURL = baseURL
        self.host = host
        self.session = session
        let trimmed = visitorToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self._visitorToken = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    // MARK: - Identity

    /// Ensures a credentialed visitor session (`ci-...`) via `POST /api/widget/identity`.
    /// Stores the returned `visitor_token` on this client so subsequent `/api/widget/*`
    /// requests automatically carry the `X-Chatty-Visitor` header.
    public func ensureIdentity(identityToken: String? = nil, newConversation: Bool = false) async throws -> ChattyIdentityResponse {
        var request = try makeRequest(path: "/api/widget/identity", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "bot_id": botId,
            "new_conversation": newConversation,
        ]
        if let identityToken, !identityToken.isEmpty {
            body["identity_token"] = identityToken
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        let decoded: ChattyIdentityResponse = try Self.decode(data)
        self.visitorToken = decoded.visitor_token
        return decoded
    }

    /// Associates this visitor session with a signed backend identity JWT.
    public func identify(identityToken: String) async throws -> ChattyIdentityResponse {
        try await ensureIdentity(identityToken: identityToken, newConversation: false)
    }

    /// Revokes the active visitor credential on the backend and clears the local token.
    public func logout() async throws {
        defer { self.visitorToken = nil }
        guard visitorToken != nil else { return }
        var request = try makeRequest(path: "/api/widget/identity/logout", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["bot_id": botId])
        let (_, response) = try await session.data(for: request)
        try Self.checkStatus(response)
    }

    // MARK: - Theme & Chat

    public func getTheme() async throws -> ChattyTheme {
        let request = try makeRequest(
            path: "/api/widget/theme",
            method: "GET",
            queryItems: [
                URLQueryItem(name: "bot_id", value: botId),
                URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970 * 1000))),
            ]
        )
        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        return try Self.decode(data)
    }

    public func sendMessage(sessionId: String, text: String, visitorTimezone: String = "UTC") async throws -> ChattyChatResponse {
        var request = try makeRequest(path: "/api/widget/chat", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "bot_id": botId,
            "session_id": sessionId,
            "text": text,
            "visitor_timezone": visitorTimezone,
        ]
        if let host { body["host"] = host }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        return try Self.decode(data)
    }

    public func sendMessageStream(sessionId: String, text: String, visitorTimezone: String = "UTC") async throws -> AsyncThrowingStream<String, Error> {
        var request = try makeRequest(path: "/api/widget/chat/stream", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body: [String: Any] = [
            "bot_id": botId,
            "session_id": sessionId,
            "text": text,
            "visitor_timezone": visitorTimezone,
        ]
        if let host { body["host"] = host }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await session.bytes(for: request)
        try Self.checkStatus(response)

        return AsyncThrowingStream { continuation in
            let streamTask = Task {
                do {
                    var emittedAnyToken = false
                    for try await rawLine in bytes.lines {
                        if Task.isCancelled { break }
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        if line.isEmpty || line.hasPrefix(":") { continue }
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload.isEmpty || payload == "[DONE]" { continue }

                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            continue
                        }

                        if let eventType = json["type"] as? String {
                            switch eventType {
                            case "token", "delta":
                                if let chunk = json["text"] as? String, !chunk.isEmpty {
                                    emittedAnyToken = true
                                    continuation.yield(chunk)
                                }
                            case "done":
                                if !emittedAnyToken, let reply = json["reply"] as? String, !reply.isEmpty {
                                    continuation.yield(reply)
                                }
                                continuation.finish()
                                return
                            case "paused":
                                continuation.finish()
                                return
                            case "error":
                                let detail = (json["detail"] as? String)
                                    ?? (json["error"] as? String)
                                    ?? "Stream interrupted"
                                continuation.finish(throwing: ChattyError.streamError(detail))
                                return
                            default:
                                break
                            }
                        } else {
                            // Backward-compatible legacy SSE payload format
                            if let done = json["done"] as? Bool, done {
                                continuation.finish()
                                return
                            }
                            if let err = json["error"] as? String, !err.isEmpty {
                                continuation.finish(throwing: ChattyError.streamError(err))
                                return
                            }
                            if let token = json["token"] as? String, !token.isEmpty {
                                emittedAnyToken = true
                                continuation.yield(token)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                streamTask.cancel()
            }
        }
    }

    public func sendMedia(sessionId: String, fileURL: URL, mimeType: String, text: String = "", visitorTimezone: String = "UTC") async throws -> ChattyChatResponse {
        try Self.enforceFileSizeLimit(fileURL: fileURL, maxBytes: Self.maxMediaUploadBytes)
        let fileData = try Data(contentsOf: fileURL)
        if fileData.count > Self.maxMediaUploadBytes {
            throw ChattyError.fileTooLarge(maxBytes: Self.maxMediaUploadBytes)
        }

        let boundary = "ChattyBoundary-\(UUID().uuidString)"
        var request = try makeRequest(path: "/api/widget/chat/media", method: "POST")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let safeFilename = Self.sanitizeMultipartHeaderValue(fileURL.lastPathComponent, fallback: "upload")
        let safeMime = Self.sanitizeMultipartHeaderValue(mimeType, fallback: "application/octet-stream")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("bot_id", botId)
        appendField("session_id", sessionId)
        appendField("text", text)
        appendField("visitor_timezone", visitorTimezone)
        if let host { appendField("host", host) }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFilename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(safeMime)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        return try Self.decode(data)
    }

    /// Server-side speech-to-text for the mic button. Accepts wav/mp3/ogg/aac/aiff/flac
    /// (not webm) up to 10MB. Returns the transcribed text, or "" if speech wasn't detected.
    public func transcribe(fileURL: URL, mimeType: String) async throws -> String {
        try Self.enforceFileSizeLimit(fileURL: fileURL, maxBytes: Self.maxAudioUploadBytes)
        let fileData = try Data(contentsOf: fileURL)
        if fileData.count > Self.maxAudioUploadBytes {
            throw ChattyError.fileTooLarge(maxBytes: Self.maxAudioUploadBytes)
        }

        let boundary = "ChattyBoundary-\(UUID().uuidString)"
        var request = try makeRequest(path: "/api/widget/transcribe", method: "POST")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let safeFilename = Self.sanitizeMultipartHeaderValue(fileURL.lastPathComponent, fallback: "audio.m4a")
        let safeMime = Self.sanitizeMultipartHeaderValue(mimeType, fallback: "audio/mp4")

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"bot_id\"\r\n\r\n".utf8))
        body.append(Data("\(botId)\r\n".utf8))

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFilename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(safeMime)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        struct TranscribeResponse: Decodable { let text: String }
        let decoded: TranscribeResponse = try Self.decode(data)
        return decoded.text
    }

    // MARK: - Voice

    /// Creates a short-lived LiveKit participant token. Connect the returned
    /// values with the official LiveKit Swift client; API keys and provider
    /// credentials remain on Chatty's backend.
    public func createVoiceToken(
        sessionId: String,
        participantName: String = "Visitor",
        visitorTimezone: String = TimeZone.current.identifier,
        roomNonce: String? = nil,
        voiceLanguage: String? = nil
    ) async throws -> ChattyVoiceToken {
        var request = try makeRequest(path: "/api/widget/voice/token", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = [
            "bot_id": botId,
            "session_id": sessionId,
            "participant_name": participantName,
            "visitor_timezone": visitorTimezone,
        ]
        if let roomNonce, !roomNonce.isEmpty {
            payload["room_nonce"] = roomNonce
        }
        if let voiceLanguage, !voiceLanguage.isEmpty {
            payload["voice_language"] = voiceLanguage
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        return try Self.decode(data)
    }

    /// Resets the conversation transcript associated with a voice session.
    public func resetVoiceSession(sessionId: String) async throws {
        var request = try makeRequest(path: "/api/widget/voice/reset", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "bot_id": botId,
            "session_id": sessionId,
        ])
        let (_, response) = try await session.data(for: request)
        try Self.checkStatus(response)
    }

    /// Periodic keepalive ping while a voice session is active.
    public func keepaliveVoice(sessionId: String? = nil) async throws {
        var request = try makeRequest(path: "/api/widget/voice/keepalive", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["bot_id": botId]
        if let sessionId, !sessionId.isEmpty {
            payload["session_id"] = sessionId
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, response) = try await session.data(for: request)
        try Self.checkStatus(response)
    }

    /// Fetches the public voice configuration for this bot.
    public func getVoiceConfig() async throws -> ChattyVoiceConfig {
        let request = try makeRequest(
            path: "/api/widget/voice/config",
            method: "GET",
            queryItems: [URLQueryItem(name: "bot_id", value: botId)]
        )
        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        return try Self.decode(data)
    }

    // MARK: - Push, Feedback, CSAT & Polling

    /// Registers a native push token (APNs/FCM/OneSignal) with Chatty's backend.
    public func registerPushToken(
        token: String,
        platform: String = "ios",
        deviceId: String? = nil,
        sessionId: String? = nil
    ) async throws {
        var request = try makeRequest(path: "/api/widget/notifications/register", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = [
            "bot_id": botId,
            "subscription_id": token,
            "platform": platform,
            "channel": "push",
        ]
        if let sessionId, !sessionId.isEmpty {
            payload["session_id"] = sessionId
        }
        if let deviceId, !deviceId.isEmpty {
            payload["external_id"] = deviceId
            payload["metadata"] = ["device_id": deviceId]
        } else if let sessionId, !sessionId.isEmpty {
            payload["external_id"] = sessionId
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, response) = try await session.data(for: request)
        try Self.checkStatus(response)
    }

    /// Submits per-message thumbs feedback (`"up"` or `"down"`).
    public func submitFeedback(sessionId: String, rating: String) async throws {
        var request = try makeRequest(path: "/api/widget/feedback", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "bot_id": botId,
            "session_id": sessionId,
            "rating": rating,
        ])
        let (_, response) = try await session.data(for: request)
        try Self.checkStatus(response)
    }

    /// Submits a 1–5 star CSAT rating with an optional comment.
    public func submitCsat(sessionId: String, rating: Int, comment: String? = nil) async throws {
        var request = try makeRequest(path: "/api/widget/csat", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = [
            "bot_id": botId,
            "session_id": sessionId,
            "rating": rating,
        ]
        if let comment, !comment.isEmpty {
            payload["comment"] = comment
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, response) = try await session.data(for: request)
        try Self.checkStatus(response)
    }

    public func poll(sessionId: String, after: String) async throws -> ChattyPollResponse {
        let request = try makeRequest(
            path: "/api/widget/poll",
            method: "GET",
            queryItems: [
                URLQueryItem(name: "bot_id", value: botId),
                URLQueryItem(name: "session_id", value: sessionId),
                URLQueryItem(name: "after", value: after),
            ]
        )
        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response)
        return try Self.decode(data)
    }

    // MARK: - Helpers

    private func buildURL(path: String, queryItems: [URLQueryItem]? = nil) throws -> URL {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBase.isEmpty,
              var components = URLComponents(string: "\(trimmedBase)\(path)"),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            throw ChattyError.invalidURL
        }
        if let queryItems {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw ChattyError.invalidURL
        }
        return url
    }

    private func makeRequest(path: String, method: String, queryItems: [URLQueryItem]? = nil) throws -> URLRequest {
        let url = try buildURL(path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("ios", forHTTPHeaderField: "X-Chatty-Channel")
        request.setValue("ios", forHTTPHeaderField: "X-Chatty-Platform")
        if let token = visitorToken {
            request.setValue(token, forHTTPHeaderField: "X-Chatty-Visitor")
        }
        return request
    }

    internal static func sanitizeMultipartHeaderValue(_ value: String, fallback: String) -> String {
        let sanitized = value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? fallback : sanitized
    }

    private static func enforceFileSizeLimit(fileURL: URL, maxBytes: Int) throws {
        if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize,
           size > maxBytes {
            throw ChattyError.fileTooLarge(maxBytes: maxBytes)
        }
    }

    private static func checkStatus(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 429 { throw ChattyError.rateLimited }
        if http.statusCode == 403 { throw ChattyError.domainNotAllowed }
        if !(200...299).contains(http.statusCode) { throw ChattyError.http(http.statusCode) }
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ChattyError.decoding(error)
        }
    }
}
