import SwiftUI
#if os(iOS)
import UIKit
import WebKit
#endif

/// Defaults to the production Chatty web embed host (not the `api.` backend host).
public let chattyDefaultEmbedBaseURL = "https://chatty.personaliai.com"

internal enum ChattyEmbedNavigationAction: Equatable {
    case allowInWebView
    case openExternally
    case block
}

/// Safely constructs an HTTPS embed URL for `ChattyEmbedView` and `ChattyVoiceView`.
/// Returns `nil` instead of crashing when `baseURL` or `botId` is malformed or non-HTTPS.
internal func chattyBuildEmbedURL(
    botId: String,
    baseURL: String = chattyDefaultEmbedBaseURL,
    voiceOnly: Bool = false
) -> URL? {
    let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let trimmedBotId = botId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedBase.isEmpty,
          !trimmedBotId.isEmpty,
          var components = URLComponents(string: trimmedBase),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty else {
        return nil
    }

    var allowedSegment = CharacterSet.urlPathAllowed
    allowedSegment.remove(charactersIn: "/?#")
    guard let encodedBotId = trimmedBotId.addingPercentEncoding(withAllowedCharacters: allowedSegment) else {
        return nil
    }

    let basePath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    components.percentEncodedPath = basePath.isEmpty ? "/embed/\(encodedBotId)" : "/\(basePath)/embed/\(encodedBotId)"

    var items = [
        URLQueryItem(name: "platform", value: "ios"),
        URLQueryItem(name: "safeArea", value: "true"),
    ]
    if voiceOnly {
        items.append(URLQueryItem(name: "voice", value: "only"))
    }
    components.queryItems = items
    return components.url
}

/// Evaluates whether a WebView navigation request should stay in the embed WebView,
/// open externally in Safari/Mail/Phone, or be blocked (fail closed).
internal func chattyEvaluateEmbedNavigation(url: URL?, embedHost: String?) -> ChattyEmbedNavigationAction {
    guard let url, let scheme = url.scheme?.lowercased() else {
        return .block
    }

    if scheme == "https",
       let host = url.host?.lowercased(), !host.isEmpty,
       let expected = embedHost?.lowercased(), !expected.isEmpty,
       host == expected {
        return .allowInWebView
    }

    switch scheme {
    case "https", "http":
        guard let host = url.host, !host.isEmpty else { return .block }
        return .openExternally
    case "mailto", "tel":
        return .openExternally
    default:
        // Fail closed on file:, javascript:, data:, blob:, about:, intent:, and custom schemes.
        return .block
    }
}

/// Checks that a WebKit media-capture permission request originates from the
/// exact HTTPS embed host before granting microphone/camera access.
internal func chattyIsSameEmbedOrigin(protocolName: String, host: String, embedHost: String?) -> Bool {
    guard protocolName.lowercased() == "https",
          !host.isEmpty,
          let expected = embedHost?.lowercased(), !expected.isEmpty else {
        return false
    }
    return host.lowercased() == expected
}

#if os(iOS)
/// Full Chatty web widget embed backed by a hardened `WKWebView`.
///
/// Configures inline media playback for LiveKit voice UI, grants media-capture
/// permissions strictly to the exact HTTPS embed origin, enforces a fail-closed
/// `WKNavigationDelegate` allowlist, and reloads automatically when `botId`,
/// `baseURL`, or `voiceOnly` changes.
public struct ChattyEmbedView: UIViewRepresentable {
    public let botId: String
    public let baseURL: String
    public let voiceOnly: Bool

    public init(
        botId: String,
        baseURL: String = chattyDefaultEmbedBaseURL,
        voiceOnly: Bool = false
    ) {
        self.botId = botId
        self.baseURL = baseURL
        self.voiceOnly = voiceOnly
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.backgroundColor = .clear
        webView.isOpaque = false
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        loadIfNeeded(webView: webView, coordinator: context.coordinator)
        return webView
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {
        loadIfNeeded(webView: uiView, coordinator: context.coordinator)
    }

    public static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    private func loadIfNeeded(webView: WKWebView, coordinator: Coordinator) {
        let key = "\(botId)|\(baseURL)|\(voiceOnly)"
        guard coordinator.lastLoadedKey != key else { return }
        coordinator.lastLoadedKey = key

        if let url = chattyBuildEmbedURL(botId: botId, baseURL: baseURL, voiceOnly: voiceOnly) {
            coordinator.embedHost = url.host
            webView.load(URLRequest(url: url))
        } else {
            coordinator.embedHost = nil
            webView.stopLoading()
        }
    }

    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        internal var embedHost: String?
        internal var lastLoadedKey: String?

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            switch chattyEvaluateEmbedNavigation(url: url, embedHost: embedHost) {
            case .allowInWebView:
                decisionHandler(.allow)
            case .openExternally:
                if let url,
                   navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
                    DispatchQueue.main.async {
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    }
                }
                decisionHandler(.cancel)
            case .block:
                decisionHandler(.cancel)
            }
        }

        public func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            if chattyIsSameEmbedOrigin(protocolName: origin.protocol, host: origin.host, embedHost: embedHost) {
                decisionHandler(.grant)
            } else {
                decisionHandler(.deny)
            }
        }
    }
}
#else
/// macOS fallback: opens the hosted Chatty embed URL in the default browser
/// when valid. Native API calls (`ChattyClient`, `ChattyChatView`) remain
/// directly available on macOS.
public struct ChattyEmbedView: View {
    public let botId: String
    public let baseURL: String
    public let voiceOnly: Bool

    public init(
        botId: String,
        baseURL: String = chattyDefaultEmbedBaseURL,
        voiceOnly: Bool = false
    ) {
        self.botId = botId
        self.baseURL = baseURL
        self.voiceOnly = voiceOnly
    }

    public var body: some View {
        if let url = chattyBuildEmbedURL(botId: botId, baseURL: baseURL, voiceOnly: voiceOnly) {
            Link(voiceOnly ? "Open Chatty voice agent" : "Open Chatty chat", destination: url)
        } else {
            Text("Invalid Chatty embed URL")
                .foregroundColor(.secondary)
        }
    }
}
#endif
