import Foundation

public enum ChattyRole: String, Codable {
    case user, assistant, agent
}

public struct ChattyMessage: Identifiable, Codable {
    public let id: String
    public let role: ChattyRole
    public let text: String
    public let createdAt: String
    public let fileURL: URL?

    public init(id: String = UUID().uuidString, role: ChattyRole, text: String, createdAt: String = ISO8601DateFormatter().string(from: Date()), fileURL: URL? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.fileURL = fileURL
    }
}

/// Drives a full Chatty conversation: loads bot theme/config, manages the
/// credentialed session identity in Keychain storage, streams messages, and
/// polls for human-agent replies while active.
@MainActor
public final class ChattyViewModel: ObservableObject {
    @Published public private(set) var theme: ChattyTheme?
    @Published public private(set) var ready: Bool = false
    @Published public private(set) var messages: [ChattyMessage] = []
    @Published public private(set) var sending: Bool = false
    @Published public private(set) var aiPaused: Bool = false
    @Published public private(set) var error: String?

    private let client: ChattyClient
    private let botId: String
    private let hostKey: String
    private let pollIntervalSeconds: Double
    private let visitorTimezone: String
    private let store: ChattySecureStore
    public var onMessage: ((ChattyMessage) -> Void)?

    public private(set) var sessionId: String?
    private var lastPollAt: String = ISO8601DateFormatter().string(from: Date())
    private var pollTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var chatGeneration: Int = 0

    public init(
        botId: String,
        baseURL: String = chattyDefaultBaseURL,
        host: String? = nil,
        hostKey: String = "app",
        pollIntervalSeconds: Double = 4.0,
        // Real IANA zone (e.g. "Asia/Colombo"), not a literal "UTC" default — the
        // assistant uses this to skip asking the visitor for their timezone (see
        // widget_brain.py's scheduling prompt), same as the web widget already
        // does via Intl.DateTimeFormat().resolvedOptions().timeZone.
        visitorTimezone: String = TimeZone.current.identifier
    ) {
        let store = ChattySecureStore.shared
        let storedToken = ChattySession.getVisitorToken(botId: botId, hostKey: hostKey, store: store)
        self.botId = botId
        self.client = ChattyClient(botId: botId, baseURL: baseURL, host: host, visitorToken: storedToken)
        self.hostKey = hostKey
        self.pollIntervalSeconds = pollIntervalSeconds
        self.visitorTimezone = visitorTimezone
        self.store = store
        self.sessionId = ChattySession.getSessionId(botId: botId, hostKey: hostKey, store: store)
    }

    internal init(
        botId: String,
        client: ChattyClient,
        hostKey: String = "app",
        pollIntervalSeconds: Double = 4.0,
        visitorTimezone: String = TimeZone.current.identifier,
        store: ChattySecureStore = ChattySecureStore(inMemory: true)
    ) {
        self.botId = botId
        self.client = client
        self.hostKey = hostKey
        self.pollIntervalSeconds = pollIntervalSeconds
        self.visitorTimezone = visitorTimezone
        self.store = store
        if let storedToken = ChattySession.getVisitorToken(botId: botId, hostKey: hostKey, store: store),
           client.visitorToken == nil {
            client.visitorToken = storedToken
        }
        self.sessionId = ChattySession.getSessionId(botId: botId, hostKey: hostKey, store: store)
    }

    public func load() {
        guard !ready else { return }
        loadMessages()
        Task { [weak self] in
            guard let self else { return }
            do {
                let theme = try await self.client.getTheme()
                self.theme = theme
                await self.ensureCredentialedSession()
                if self.messages.isEmpty, let welcome = theme.welcome_message, !welcome.isEmpty {
                    self.messages = [ChattyMessage(id: "welcome", role: .assistant, text: welcome)]
                    self.saveMessages()
                }
                self.ready = true
                self.startPolling()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    deinit {
        pollTask?.cancel()
        sendTask?.cancel()
    }

    // MARK: - Identity & Push

    /// Associates this conversation with a signed backend identity JWT.
    public func identify(identityToken: String) async throws {
        sendTask?.cancel()
        sendTask = nil
        sending = false
        chatGeneration += 1

        let identity = try await client.identify(identityToken: identityToken)
        persistIdentity(identity)
        aiPaused = false
        error = nil
        lastPollAt = ISO8601DateFormatter().string(from: Date())

        if let welcome = theme?.welcome_message, !welcome.isEmpty {
            messages = [ChattyMessage(id: "welcome", role: .assistant, text: welcome)]
        } else {
            messages = []
        }
        saveMessages()
    }

    /// Revokes the active visitor credential, clears persisted secure storage and
    /// local message history, and immediately bootstraps a fresh anonymous `ci-`
    /// session so the view model is never left wedged with `sessionId == nil`.
    public func logout() async throws {
        sendTask?.cancel()
        sendTask = nil
        stopPolling()
        sending = false
        chatGeneration += 1

        var logoutError: Error?
        do {
            try await client.logout()
        } catch {
            logoutError = error
        }

        ChattySession.clearSession(botId: botId, hostKey: hostKey, store: store)
        UserDefaults.standard.removeObject(forKey: messagesStorageKey)
        sessionId = nil
        aiPaused = false
        error = nil
        lastPollAt = ISO8601DateFormatter().string(from: Date())
        if let welcome = theme?.welcome_message, !welcome.isEmpty {
            messages = [ChattyMessage(id: "welcome", role: .assistant, text: welcome)]
        } else {
            messages = []
        }
        saveMessages()

        await ensureCredentialedSession()
        if ready {
            startPolling()
        }

        if let logoutError {
            throw logoutError
        }
    }

    /// Registers an APNs/push device token for this bot and active session.
    public func registerPushToken(token: String, platform: String = "ios", deviceId: String? = nil) async throws {
        try await client.registerPushToken(token: token, platform: platform, deviceId: deviceId, sessionId: sessionId)
    }

    /// Submits per-message thumbs feedback (`"up"` or `"down"`).
    public func submitFeedback(rating: String) async throws {
        guard let sid = sessionId else { return }
        try await client.submitFeedback(sessionId: sid, rating: rating)
    }

    /// Submits a 1–5 star CSAT rating and optional comment.
    public func submitCsat(rating: Int, comment: String? = nil) async throws {
        guard let sid = sessionId else { return }
        try await client.submitCsat(sessionId: sid, rating: rating, comment: comment)
    }

    private func ensureCredentialedSession() async {
        do {
            let identity = try await client.ensureIdentity()
            persistIdentity(identity)
        } catch {
            // Backward-compatible fallback for older backends without /api/widget/identity
            self.sessionId = ChattySession.getOrCreateSessionId(botId: botId, hostKey: hostKey, store: store)
        }
    }

    private func persistIdentity(_ identity: ChattyIdentityResponse) {
        self.sessionId = identity.session_id
        ChattySession.saveSessionId(identity.session_id, botId: botId, hostKey: hostKey, store: store)
        ChattySession.saveVisitorToken(identity.visitor_token, botId: botId, hostKey: hostKey, store: store)
    }

    // MARK: - Persistence

    private var messagesStorageKey: String {
        "chatty_msgs_\(botId)_\(hostKey)"
    }

    private func saveMessages() {
        let toSave = Array(messages.suffix(100))
        if let data = try? JSONEncoder().encode(toSave) {
            UserDefaults.standard.set(data, forKey: messagesStorageKey)
        }
    }

    private func loadMessages() {
        if let data = UserDefaults.standard.data(forKey: messagesStorageKey),
           let cached = try? JSONDecoder().decode([ChattyMessage].self, from: data) {
            self.messages = cached
        }
    }

    // MARK: - Polling (lifecycle-managed, leak-free)

    internal static func mapPollSenderToRole(_ sender: String) -> ChattyRole {
        let normalized = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (normalized == "human" || normalized == "agent") ? .agent : .assistant
    }

    public func startPolling() {
        pollTask?.cancel()
        let intervalNs = UInt64(max(1.0, pollIntervalSeconds) * 1_000_000_000)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled else { break }
                guard let self else { break }
                await self.pollOnce()
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func pollOnce() async {
        guard let sid = sessionId else { return }
        do {
            let res = try await client.poll(sessionId: sid, after: lastPollAt)
            if let last = res.messages.last {
                lastPollAt = last.created_at
                let newMessages = res.messages.map {
                    ChattyMessage(
                        role: Self.mapPollSenderToRole($0.sender),
                        text: $0.content,
                        createdAt: $0.created_at
                    )
                }
                messages.append(contentsOf: newMessages)
                saveMessages()
                newMessages.forEach { onMessage?($0) }
            }
            aiPaused = res.ai_paused ?? false
        } catch {
            // silent — polling failures shouldn't surface as user-facing errors
        }
    }

    // MARK: - Messaging

    public func sendText(_ text: String) {
        if #available(iOS 15.0, *) {
            sendTextStream(text)
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sid = sessionId else { return }
        messages.append(ChattyMessage(role: .user, text: trimmed))
        saveMessages()
        sending = true
        error = nil
        let generation = chatGeneration
        sendTask?.cancel()
        sendTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.sendViaNonStreaming(trimmed, sessionId: sid, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                if self.chatGeneration == generation {
                    self.error = error.localizedDescription
                }
            }
            if self.chatGeneration == generation {
                self.sending = false
            }
        }
    }

    /// The non-streaming send + assistant-reply-append, shared by sendText's
    /// pre-iOS-15 path and sendTextStream's failure fallback below. Assumes
    /// the user message was already appended by the caller.
    private func sendViaNonStreaming(_ trimmed: String, sessionId sid: String, generation: Int) async throws {
        let res = try await client.sendMessage(sessionId: sid, text: trimmed, visitorTimezone: visitorTimezone)
        try Task.checkCancellation()
        guard chatGeneration == generation else { return }
        self.aiPaused = res.ai_paused ?? false
        if !(res.ai_paused ?? false), !res.reply.isEmpty {
            let reply = ChattyMessage(role: .assistant, text: res.reply)
            self.messages.append(reply)
            self.saveMessages()
            self.onMessage?(reply)
        }
    }

    @available(iOS 15.0, *)
    public func sendTextStream(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sid = sessionId else { return }
        messages.append(ChattyMessage(role: .user, text: trimmed))
        saveMessages()
        sending = true
        error = nil
        let generation = chatGeneration
        sendTask?.cancel()
        sendTask = Task { [weak self] in
            guard let self else { return }
            let replyId = UUID().uuidString
            var replyStarted = false
            var receivedAnyEvent = false
            do {
                let stream = try await self.client.sendMessageStream(sessionId: sid, text: trimmed, visitorTimezone: self.visitorTimezone)
                try Task.checkCancellation()
                guard self.chatGeneration == generation else { return }

                var currentReplyText = ""
                let initialReply = ChattyMessage(id: replyId, role: .assistant, text: currentReplyText)
                self.messages.append(initialReply)
                replyStarted = true

                for try await token in stream {
                    try Task.checkCancellation()
                    guard self.chatGeneration == generation else { return }
                    receivedAnyEvent = true
                    currentReplyText += token
                    if let index = self.messages.firstIndex(where: { $0.id == replyId }) {
                        self.messages[index] = ChattyMessage(id: replyId, role: .assistant, text: currentReplyText, createdAt: initialReply.createdAt)
                    }
                }

                guard self.chatGeneration == generation else { return }
                if currentReplyText.isEmpty {
                    self.messages.removeAll { $0.id == replyId }
                } else {
                    self.saveMessages()
                    if let finalMsg = self.messages.first(where: { $0.id == replyId }) {
                        self.onMessage?(finalMsg)
                    }
                }
            } catch is CancellationError {
                if replyStarted && self.chatGeneration == generation {
                    self.messages.removeAll { $0.id == replyId }
                    self.saveMessages()
                }
                return
            } catch {
                guard !Task.isCancelled, self.chatGeneration == generation else { return }
                let receivedServerError: Bool
                if let chattyError = error as? ChattyError {
                    switch chattyError {
                    case .streamError, .rateLimited, .domainNotAllowed:
                        receivedServerError = true
                    default:
                        receivedServerError = false
                    }
                } else {
                    receivedServerError = false
                }

                if replyStarted {
                    self.messages.removeAll { $0.id == replyId }
                    self.saveMessages()
                }

                if receivedServerError || receivedAnyEvent {
                    // The server already accepted the turn (emitted a mid-stream error,
                    // rate-limit/403, or partial tokens). Never resend via /api/widget/chat
                    // to avoid persisting duplicate user turns.
                    self.error = error.localizedDescription
                } else {
                    // Stream failed before any server event arrived — fall back cleanly
                    // to non-streaming POST /api/widget/chat.
                    do {
                        try await self.sendViaNonStreaming(trimmed, sessionId: sid, generation: generation)
                    } catch is CancellationError {
                        return
                    } catch {
                        if self.chatGeneration == generation {
                            self.error = error.localizedDescription
                        }
                    }
                }
            }
            if self.chatGeneration == generation {
                self.sending = false
            }
        }
    }

    /// Clears the local conversation, cancels any in-flight send, and starts a
    /// fresh session — the native equivalent of web's header "clear chat" button.
    public func clearChat() {
        sendTask?.cancel()
        sendTask = nil
        sending = false
        chatGeneration += 1
        let generation = chatGeneration

        let hasActiveToken = client.visitorToken != nil
        sessionId = ChattySession.newSession(botId: botId, hostKey: hostKey, store: store)
        Task { [weak self] in
            guard let self else { return }
            if let rotated = try? await self.client.ensureIdentity(newConversation: hasActiveToken),
               self.chatGeneration == generation {
                self.persistIdentity(rotated)
            }
        }

        if let welcome = theme?.welcome_message, !welcome.isEmpty {
            messages = [ChattyMessage(id: "welcome", role: .assistant, text: welcome)]
        } else {
            messages = []
        }
        aiPaused = false
        error = nil
        saveMessages()
        lastPollAt = ISO8601DateFormatter().string(from: Date())
    }

    /// Uploads a recorded voice note for server-side transcription (mic button). Result is
    /// delivered via `onResult` rather than a thrown error since a failed transcription
    /// shouldn't surface as a chat error banner.
    public func transcribeVoiceNote(fileURL: URL, mimeType: String, onResult: @escaping (String?) -> Void) {
        Task { [weak self] in
            guard let self else {
                onResult(nil)
                return
            }
            let text = try? await self.client.transcribe(fileURL: fileURL, mimeType: mimeType)
            onResult(text?.isEmpty == false ? text : nil)
        }
    }

    public func sendImage(fileURL: URL, mimeType: String, caption: String = "") {
        guard let sid = sessionId else { return }
        messages.append(ChattyMessage(role: .user, text: caption, fileURL: fileURL))
        saveMessages()
        sending = true
        error = nil
        let generation = chatGeneration
        sendTask?.cancel()
        sendTask = Task { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.sendMedia(sessionId: sid, fileURL: fileURL, mimeType: mimeType, text: caption, visitorTimezone: self.visitorTimezone)
                try Task.checkCancellation()
                guard self.chatGeneration == generation else { return }
                self.aiPaused = res.ai_paused ?? false
                if !(res.ai_paused ?? false), !res.reply.isEmpty {
                    let reply = ChattyMessage(role: .assistant, text: res.reply)
                    self.messages.append(reply)
                    self.saveMessages()
                    self.onMessage?(reply)
                }
            } catch is CancellationError {
                return
            } catch {
                if self.chatGeneration == generation {
                    self.error = error.localizedDescription
                }
            }
            if self.chatGeneration == generation {
                self.sending = false
            }
        }
    }
}
