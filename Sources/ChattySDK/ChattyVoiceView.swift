import SwiftUI

/// Standalone LiveKit voice-agent UI backed by Chatty's hardened web embed.
/// Reuses `ChattyEmbedView` with `voiceOnly: true` for inline media playback,
/// same-origin media capture permissions, and strict HTTPS navigation filtering.
public struct ChattyVoiceView: View {
    public let botId: String
    public let baseURL: String

    public init(botId: String, baseURL: String = chattyDefaultEmbedBaseURL) {
        self.botId = botId
        self.baseURL = baseURL
    }

    public var body: some View {
        ChattyEmbedView(botId: botId, baseURL: baseURL, voiceOnly: true)
    }
}
