import SwiftUI
import PhotosUI
import UserNotifications
import CoreLocation
import UniformTypeIdentifiers
#if os(iOS)
import AVFoundation
import UIKit
#endif

/// Full Chatty chat screen: header (with notification/clear-chat actions),
/// message list, conversation starters, typing indicator, and composer (emoji
/// picker, attach menu, mic recording). Equivalent to the web widget's embed
/// iframe content — sizing/spacing/structure below is ported 1:1 from
/// EmbedClient.tsx + globals.css + widget.js.
///
/// Mic recording and camera capture are iOS-only (guarded via `#if os(iOS)`
/// throughout) since this package also builds for macOS, where
/// AVAudioSession/UIImagePickerController don't exist — those two composer
/// buttons simply don't appear when built for macOS.
public struct ChattyChatView: View {
    @StateObject private var viewModel: ChattyViewModel
    @StateObject private var locationFetcher = ChattyLocationFetcher()
    @Environment(\.scenePhase) private var scenePhase
    @State private var input: String = ""

    /// Called when the header's notification-bell button is tapped, after the OS
    /// notification-permission prompt has been resolved either way. Native apps still need
    /// their own push infrastructure (FCM/APNs) to actually *deliver* a notification when a
    /// reply arrives while backgrounded — this SDK only handles the local permission ask.
    public var onNotificationBellPress: (() -> Void)?
    /// Renders a close (✕) button in the header when provided — pass this instead of relying
    /// only on swipe-to-dismiss when embedding `ChattyChatView` in your own sheet/dialog.
    /// `ChattyLauncher` already does this for you.
    public var onClose: (() -> Void)?
    /// Shows the composer's mic button and, on tap, requests microphone access (a dangerous
    /// permission) via `AVAudioSession.requestRecordPermission`. Set `false` to hide the button
    /// entirely — the SDK then never calls that API, so your app fully controls if/when/how mic
    /// access is ever requested (including not at all). Your app's `NSMicrophoneUsageDescription`
    /// Info.plist entry is still required if you leave this `true`; see the README's Permissions
    /// section. Default `true`.
    public var enableVoiceNotes: Bool
    /// Shows the header's notification-bell button and, on tap, requests notification
    /// authorization via `UNUserNotificationCenter.requestAuthorization`. Set `false` to hide the
    /// button entirely — the SDK then never calls that API. Default `true`.
    public var enableNotificationBell: Bool
    /// Shows the attach menu's "Location" option and, on tap, requests when-in-use location
    /// authorization via `CLLocationManager`. Set `false` to hide the option entirely — the SDK
    /// then never calls that API. Matches the web widget's behavior: drops a Google Maps link
    /// for the current fix into the composer text (not a special message type, and not sent
    /// automatically — the user still taps send). Your app's `NSLocationWhenInUseUsageDescription`
    /// Info.plist entry is still required if you leave this `true`; see the README's Permissions
    /// section. Default `true`.
    public var enableLocationSharing: Bool

    public init(
        botId: String,
        baseURL: String = chattyDefaultBaseURL,
        host: String? = nil,
        onMessage: ((ChattyMessage) -> Void)? = nil,
        onNotificationBellPress: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        enableVoiceNotes: Bool = true,
        enableNotificationBell: Bool = true,
        enableLocationSharing: Bool = true
    ) {
        let vm = ChattyViewModel(botId: botId, baseURL: baseURL, host: host)
        vm.onMessage = onMessage
        _viewModel = StateObject(wrappedValue: vm)
        self.onNotificationBellPress = onNotificationBellPress
        self.onClose = onClose
        self.enableVoiceNotes = enableVoiceNotes
        self.enableNotificationBell = enableNotificationBell
        self.enableLocationSharing = enableLocationSharing
    }

    private var tokens: ChattyDesignTokens {
        let id = chattyNormalizeWidgetStyle(viewModel.theme?.widget_style)
        let base = chattyDesignTokens[id] ?? ChattyDesignTokens.minimalFallback
        return base.applying(viewModel.theme?.colorScheme)
    }

    private var isGradientGlow: Bool {
        chattyNormalizeWidgetStyle(viewModel.theme?.widget_style) == "gradient-glow"
            && viewModel.theme?.colorScheme?.header?.bg == nil
    }

    public var body: some View {
        let t = tokens
        let cs = viewModel.theme?.colorScheme
        let accent = chattyParseColor(cs?.sendBtn?.bg) ?? t.userBubbleBg
        let sendText = chattyParseColor(cs?.sendBtn?.text) ?? t.userBubbleText
        let inputBg = chattyParseColor(cs?.inputBar?.bg) ?? t.containerBg
        let inputIconTint = chattyParseColor(cs?.inputBar?.icon) ?? Color(red: 0.61, green: 0.64, blue: 0.69)

        VStack(spacing: 0) {
            if !viewModel.ready {
                Spacer()
                ProgressView().tint(accent)
                Spacer()
            } else {
                header(t: t)
                messageList(t: t, accent: accent)
                starters(t: t)
                if viewModel.aiPaused {
                    banner("A human agent has taken over this conversation.", bg: Color(red: 0.996, green: 0.953, blue: 0.78))
                }
                if let error = viewModel.error {
                    banner(error, bg: Color(red: 0.996, green: 0.886, blue: 0.886))
                }
                composer(t: t, accent: accent, sendText: sendText, inputBg: inputBg, iconTint: inputIconTint)
                if viewModel.theme?.hideBranding != true {
                    Text("Powered by Chatty")
                        .font(.system(size: 9))
                        .foregroundColor(t.headerText.opacity(0.45))
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 4)
                }
            }
        }
        .background(t.containerBg)
        .onAppear {
            viewModel.load()
            if viewModel.ready {
                viewModel.startPolling()
            }
        }
        .onDisappear {
            viewModel.stopPolling()
            cleanupResources()
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                if viewModel.ready {
                    viewModel.startPolling()
                }
            case .inactive, .background:
                viewModel.stopPolling()
            @unknown default:
                break
            }
        }
    }

    @ViewBuilder
    private func header(t: ChattyDesignTokens) -> some View {
        // px-4 pt-3 pb-2 on web -> 16pt horizontal, 12pt top, 8pt bottom.
        let content = HStack(spacing: 10) {
            // 44pt avatar circle (web: size-11), logo image at 34pt if set, else an icon at 24pt.
            let logoBg = chattyLogoBgColor(viewModel.theme?.widget_style) ?? t.headerText.opacity(0.08)
            ZStack {
                Circle().fill(logoBg).frame(width: 44, height: 44)
                if let urlStr = viewModel.theme?.logo_url, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { $0.resizable() } placeholder: { Color.clear }
                        .frame(width: 34, height: 34)
                        .clipShape(Circle())
                } else {
                    Image(systemName: chattyAvatarSymbol(viewModel.theme?.avatar_icon))
                        .font(.system(size: 18))
                        .foregroundColor(t.headerText)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.theme?.name ?? "Chatty Assistant")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(t.headerText)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    ChattyPulsingDot(color: Color(red: 0.133, green: 0.773, blue: 0.369))
                    Text("Online · replies instantly")
                        .font(.system(size: 10))
                        .foregroundColor(t.headerText.opacity(0.7))
                }
            }
            Spacer()
            HStack(spacing: 2) {
                if enableNotificationBell {
                    headerActionButton(systemName: "bell.fill", tint: t.headerText) { onBellPress() }
                }
                headerActionButton(systemName: "arrow.counterclockwise", tint: t.headerText) { viewModel.clearChat() }
                if let onClose {
                    headerActionButton(systemName: "xmark", tint: t.headerText, action: onClose)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)

        if isGradientGlow {
            content.background(
                LinearGradient(
                    colors: chattyGradientGlowHeaderColors.map { Color(hex: $0) },
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
        } else {
            content.background(t.headerBg)
        }
    }

    private func headerActionButton(systemName: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16))
                .foregroundColor(tint)
                .frame(width: 32, height: 32)
        }
    }

    // Requests the OS notification permission before invoking the callback — same shape as
    // Android's POST_NOTIFICATIONS ask.
    private func onBellPress() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in
            DispatchQueue.main.async { onNotificationBellPress?() }
        }
    }

    private func messageList(t: ChattyDesignTokens, accent: Color) -> some View {
        GeometryReader { outerGeo in
            // max-w-[88%] on web — computed once for the list, not per row,
            // so each bubble can still size to its own content up to this cap.
            let rowMaxWidth = (outerGeo.size.width - 32) * 0.88
            ScrollViewReader { proxy in
                ScrollView {
                    // p-4 space-y-4 on web -> 16pt padding, 16pt gap between rows.
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(viewModel.messages) { msg in
                            bubble(msg, t: t, maxWidth: rowMaxWidth).id(msg.id)
                        }
                        if viewModel.sending {
                            typingBubble(t: t, maxWidth: rowMaxWidth)
                        }
                    }
                    .padding(16)
                }
                .onChange(of: viewModel.messages.count) { _ in
                    if let last = viewModel.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
    }

    private func parsedMessage(_ text: String) -> Text {
        Text(chattySanitizedMarkdown(text))
    }

    @ViewBuilder
    private func botAvatar(t: ChattyDesignTokens) -> some View {
        ZStack {
            Circle().fill(t.botBubbleBg).frame(width: 24, height: 24)
            if viewModel.theme?.avatar_icon == "custom", let urlStr = viewModel.theme?.avatar_url, let url = URL(string: urlStr) {
                AsyncImage(url: url) { $0.resizable() } placeholder: { Color.clear }
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
            } else {
                Image(systemName: chattyAvatarSymbol(viewModel.theme?.avatar_icon))
                    .font(.system(size: 11))
                    .foregroundColor(t.botBubbleText)
            }
        }
    }

    @ViewBuilder
    private func attachmentView(for fileURL: URL, isUser: Bool, t: ChattyDesignTokens) -> some View {
        if chattyIsImageFileURL(fileURL) {
            AsyncImage(url: fileURL) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.gray.opacity(0.2) }
                .frame(width: 180, height: 130)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            let fg = isUser ? t.userBubbleText : t.botBubbleText
            HStack(spacing: 8) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 16))
                    .foregroundColor(fg)
                Text(fileURL.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(fg.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func bubble(_ message: ChattyMessage, t: ChattyDesignTokens, maxWidth: CGFloat) -> some View {
        let isUser = message.role == .user
        let radius = isUser ? t.userBubbleRadius : t.botBubbleRadius
        let showSenderTag = viewModel.theme?.showSenderTag == true
        return HStack(spacing: 0) {
            if isUser { Spacer(minLength: 0) }
            HStack(alignment: .bottom, spacing: 8) {
                if !isUser { botAvatar(t: t) }
                VStack(alignment: .leading, spacing: 2) {
                    if !isUser && showSenderTag {
                        Text(message.role == .agent ? "HUMAN AGENT" : "AI")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.6)
                            .foregroundColor(t.botBubbleText.opacity(0.5))
                            .padding(.leading, 2)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if let fileURL = message.fileURL {
                            attachmentView(for: fileURL, isUser: isUser, t: t)
                        }
                        if !message.text.isEmpty {
                            if isUser {
                                Text(message.text)
                                    .font(.system(size: 13))
                                    .foregroundColor(t.userBubbleText)
                            } else {
                                parsedMessage(message.text)
                                    .font(.system(size: 13))
                                    .foregroundColor(t.botBubbleText)
                                    .tint(t.userBubbleBg)
                            }
                        }
                    }
                    .padding(10) // p-2.5 on web
                    .background(isUser ? t.userBubbleBg : t.botBubbleBg)
                    .clipShape(ChattyBubbleShape(radius: radius, isUser: isUser))
                }
            }
            .frame(maxWidth: maxWidth) // max-w-[88%] on web — bubble still sizes to its own content up to this cap.
            if !isUser { Spacer(minLength: 0) }
        }
    }

    private func typingBubble(t: ChattyDesignTokens, maxWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                botAvatar(t: t)
                ChattyTypingDots(color: t.botBubbleText)
                    .padding(10)
                    .background(t.botBubbleBg)
                    .clipShape(ChattyBubbleShape(radius: t.botBubbleRadius, isUser: false))
            }
            .frame(maxWidth: maxWidth)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func starters(t: ChattyDesignTokens) -> some View {
        if let list = viewModel.theme?.conversation_starters, !list.isEmpty, viewModel.messages.count <= 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(list, id: \.self) { starter in
                        Button(action: { viewModel.sendText(starter) }) {
                            Text(starter)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(2)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(t.userBubbleBg.opacity(0.35)))
                        }
                        .foregroundColor(t.userBubbleBg)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
    }

    private func banner(_ text: String, bg: Color) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(Color(red: 0.216, green: 0.255, blue: 0.318))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(bg)
    }

    @State private var showEmojiPicker = false
    @State private var showAttachMenu = false
    @State private var trackedTempFiles: [URL] = []
    #if os(iOS)
    @State private var showCameraPicker = false
    @State private var showDocumentPicker = false
    @State private var isRecording = false
    @State private var recordingSeconds = 0
    @State private var audioRecorder: AVAudioRecorder?
    @State private var recordingURL: URL?
    @State private var recordingTimer: Timer?
    #endif

    // Matches the web widget exactly: drops a Google Maps link into the
    // composer text rather than sending a special "location message" type —
    // the user still has to tap send.
    private func shareLocation() {
        showAttachMenu = false
        locationFetcher.requestLocation { location in
            guard let location else { return }
            DispatchQueue.main.async {
                let link = "https://www.google.com/maps?q=\(location.coordinate.latitude),\(location.coordinate.longitude)"
                input = input.isEmpty ? "📍 My location: \(link)" : "\(input) 📍 \(link)"
            }
        }
    }

    private func trackTempFile(_ url: URL) {
        trackedTempFiles.append(url)
    }

    private func cleanupResources() {
        #if os(iOS)
        recordingTimer?.invalidate()
        recordingTimer = nil
        if let recorder = audioRecorder {
            recorder.stop()
            audioRecorder = nil
            try? AVAudioSession.sharedInstance().setActive(false)
        }
        if let recURL = recordingURL {
            try? FileManager.default.removeItem(at: recURL)
            recordingURL = nil
        }
        isRecording = false
        #endif
        for url in trackedTempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        trackedTempFiles.removeAll()
    }

    private func composer(t: ChattyDesignTokens, accent: Color, sendText: Color, inputBg: Color, iconTint: Color) -> some View {
        // Bordered rounded-16pt bar with the input on top and an icon row
        // (emoji + attach + mic + send) below, matching .chat-input-bar on web.
        VStack(alignment: .leading, spacing: 4) {
            if showEmojiPicker {
                emojiPicker
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
            if showAttachMenu {
                attachMenu(t: t)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            #if os(iOS)
            if isRecording {
                recordingIndicator
            } else {
                inputField
            }
            #else
            inputField
            #endif

            HStack(spacing: 2) {
                Button(action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        showEmojiPicker.toggle(); showAttachMenu = false
                    }
                }) {
                    Image(systemName: "face.smiling")
                        .foregroundColor(iconTint)
                        .frame(width: 28, height: 28)
                }
                Button(action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        showAttachMenu.toggle(); showEmojiPicker = false
                    }
                }) {
                    Image(systemName: "paperclip")
                        .foregroundColor(iconTint)
                        .frame(width: 28, height: 28)
                }
                #if os(iOS)
                if enableVoiceNotes {
                    Button(action: { isRecording ? stopRecordingAndTranscribe() : requestMicAndRecord() }) {
                        Image(systemName: isRecording ? "stop.circle.fill" : "mic")
                            .foregroundColor(isRecording ? Color(red: 0.937, green: 0.267, blue: 0.267) : iconTint)
                            .frame(width: 28, height: 28)
                    }
                }
                #endif
                Spacer()
                ChattySendButton(
                    style: viewModel.theme?.send_button_style,
                    accent: accent,
                    textColor: sendText,
                    enabled: !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !viewModel.sending,
                    action: send
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(inputBg)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(t.headerText.opacity(0.12)))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(10)
        .alert("Not Supported", isPresented: $showPhotoAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Photo picker requires iOS 16+.")
        }
        #if os(iOS)
        .sheet(isPresented: $showCameraPicker) {
            CameraPicker { image in
                if let data = image.jpegData(compressionQuality: 0.9) {
                    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
                    if (try? data.write(to: tempURL)) != nil {
                        trackTempFile(tempURL)
                        viewModel.sendImage(fileURL: tempURL, mimeType: "image/jpeg", caption: "")
                    }
                }
            }
        }
        .sheet(isPresented: $showDocumentPicker) {
            DocumentPicker { url in
                let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                viewModel.sendImage(fileURL: url, mimeType: mimeType, caption: "")
            }
        }
        #endif
    }

    @ViewBuilder
    private var inputField: some View {
        // The multiline `axis:`/ranged `lineLimit` TextField APIs need
        // iOS 16 — this package's deployment target is iOS 15, so fall
        // back to a single-line field there.
        if #available(iOS 16.0, *) {
            TextField("Type a message…", text: $input, axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 13))
        } else {
            TextField("Type a message…", text: $input)
                .font(.system(size: 13))
        }
    }

    private var emojiPicker: some View {
        ChattyEmojiPickerView(onPick: { emoji in input += emoji })
            .padding(.bottom, 8)
    }

    private func attachMenu(t: ChattyDesignTokens) -> some View {
        HStack(spacing: 12) {
            #if os(iOS)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                attachMenuOption(systemName: "camera.fill", label: "Camera") {
                    showAttachMenu = false
                    showCameraPicker = true
                }
            }
            #endif
            if #available(iOS 16.0, macOS 13.0, *) {
                PhotoLibraryOption(onPicked: { url, mimeType in
                    showAttachMenu = false
                    trackTempFile(url)
                    viewModel.sendImage(fileURL: url, mimeType: mimeType, caption: "")
                })
            } else {
                attachMenuOption(systemName: "photo.fill", label: "Photo Library") {
                    showAttachMenu = false
                    showPhotoAlert = true
                }
            }
            #if os(iOS)
            // UIDocumentPickerViewController is UIKit/iOS-only — no direct macOS
            // equivalent (that'd be NSOpenPanel), same asymmetry as the camera
            // option above.
            attachMenuOption(systemName: "doc.fill", label: "Documents") {
                showAttachMenu = false
                showDocumentPicker = true
            }
            #endif
            if enableLocationSharing {
                attachMenuOption(systemName: "location.fill", label: "Location", action: shareLocation)
            }
        }
        .padding(10)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(red: 0.9, green: 0.91, blue: 0.92)))
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
        .padding(.bottom, 8)
    }

    private func attachMenuOption(systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 20))
                    .foregroundColor(Color(red: 0.29, green: 0.33, blue: 0.39))
                Text(label)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.29, green: 0.33, blue: 0.39))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color(red: 0.953, green: 0.957, blue: 0.965))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    @State private var showPhotoAlert = false

    #if os(iOS)
    private var recordingIndicator: some View {
        HStack {
            HStack(spacing: 8) {
                ChattyPulsingDot(color: Color(red: 0.937, green: 0.267, blue: 0.267), size: 8)
                Text(String(format: "Recording… %d:%02d", recordingSeconds / 60, recordingSeconds % 60))
                    .font(.system(size: 13))
                    .foregroundColor(Color(red: 0.42, green: 0.45, blue: 0.5))
            }
            Spacer()
            Button("Stop", action: stopRecordingAndTranscribe)
                .font(.system(size: 13, weight: .semibold))
        }
        .padding(.vertical, 6)
    }

    private func requestMicAndRecord() {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                if granted { self.startRecording() }
            }
        }
    }

    private func startRecording() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
        } catch {
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.record()
            audioRecorder = recorder
            recordingURL = url
            recordingSeconds = 0
            isRecording = true
            recordingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                recordingSeconds += 1
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            try? session.setActive(false)
        }
    }

    private func stopRecordingAndTranscribe() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        isRecording = false
        audioRecorder?.stop()
        try? AVAudioSession.sharedInstance().setActive(false)
        guard let url = recordingURL else {
            audioRecorder = nil
            return
        }
        let duration = recordingSeconds
        audioRecorder = nil
        recordingURL = nil
        guard duration >= 1 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        viewModel.transcribeVoiceNote(fileURL: url, mimeType: "audio/mp4") { text in
            try? FileManager.default.removeItem(at: url)
            if let text, !text.isEmpty {
                input = input.isEmpty ? text : "\(input) \(text)"
            }
        }
    }
    #endif

    private func send() {
        let text = input
        input = ""
        showEmojiPicker = false
        showAttachMenu = false
        viewModel.sendText(text)
    }
}

/// Parses Markdown and strips any link whose scheme is not `https`, `http`, or `mailto`.
internal func chattySanitizedMarkdown(_ text: String) -> AttributedString {
    guard var attributed = try? AttributedString(markdown: text) else {
        return AttributedString(text)
    }
    let allowedSchemes: Set<String> = ["https", "http", "mailto"]
    let unsafeRanges: [Range<AttributedString.Index>] = attributed.runs.compactMap { run in
        guard let url = run.link else { return nil }
        guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else {
            return run.range
        }
        if (scheme == "https" || scheme == "http"), (url.host?.isEmpty != false) {
            return run.range
        }
        return nil
    }
    for range in unsafeRanges {
        attributed[range].link = nil
    }
    return attributed
}

/// Returns true when the URL points to a common image extension so non-image
/// documents render as an attachment chip instead of a broken `AsyncImage`.
internal func chattyIsImageFileURL(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff"]
    return imageExtensions.contains(ext)
}

/// bot/logo(no logoUrl)/custom(no avatarUrl) fall back to a generic chat
/// glyph; the rest map 1:1 to the dashboard's avatar_icon options.
func chattyAvatarSymbol(_ avatarIcon: String?) -> String {
    switch avatarIcon {
    case "headset": return "headphones"
    case "sparkles": return "sparkles"
    case "message": return "message.fill"
    case "user": return "person.fill"
    default: return "bubble.left.fill"
    }
}

private struct ChattyPulsingDot: View {
    let color: Color
    var size: CGFloat = 6
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color.opacity(dim ? 0.5 : 1))
            .frame(width: size, height: size)
            .onAppear {
                withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) {
                    dim = true
                }
            }
    }
}

private struct ChattyTypingDots: View {
    let color: Color
    @State private var bounce = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(color.opacity(0.4))
                    .frame(width: 6, height: 6)
                    .offset(y: bounce ? -4 : 0)
                    .animation(
                        .easeInOut(duration: 0.6).repeatForever(autoreverses: true).delay(Double(i) * 0.15),
                        value: bounce
                    )
            }
        }
        .onAppear { bounce = true }
    }
}

private struct ChattySendButton: View {
    let style: String?
    let accent: Color
    let textColor: Color
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        switch style {
        case "square":
            Button(action: action) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 14))
                    .foregroundColor(textColor)
                    .frame(width: 32, height: 32)
                    .background(accent)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }.disabled(!enabled)
        case "label":
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "paperplane.fill").font(.system(size: 13))
                    Text("Send").font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(textColor)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(accent)
                .clipShape(Capsule())
            }.disabled(!enabled)
        case "arrowUp":
            roundButton(systemName: "arrow.up")
        case "arrowRight":
            roundButton(systemName: "arrow.right")
        default: // "plane"
            roundButton(systemName: "paperplane.fill")
        }
    }

    private func roundButton(systemName: String) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14))
                .foregroundColor(textColor)
                .frame(width: 32, height: 32)
                .background(accent)
                .clipShape(Circle())
        }.disabled(!enabled)
    }
}

@available(iOS 16.0, macOS 13.0, *)
private struct PhotoLibraryOption: View {
    @State private var selectedPhotoItem: PhotosPickerItem?
    let onPicked: (URL, String) -> Void

    var body: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
            VStack(spacing: 4) {
                Image(systemName: "photo.fill")
                    .font(.system(size: 20))
                    .foregroundColor(Color(red: 0.29, green: 0.33, blue: 0.39))
                Text("Photo Library")
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.29, green: 0.33, blue: 0.39))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color(red: 0.953, green: 0.957, blue: 0.965))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let item = newItem else { return }
            let resolved = Self.resolveType(for: item.supportedContentTypes)
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("\(UUID().uuidString).\(resolved.ext)")
                    if (try? data.write(to: tempURL)) != nil {
                        await MainActor.run {
                            selectedPhotoItem = nil
                            onPicked(tempURL, resolved.mimeType)
                        }
                    }
                }
            }
        }
    }

    private static func resolveType(for types: [UTType]) -> (ext: String, mimeType: String) {
        for type in types {
            if type.conforms(to: .png) { return ("png", "image/png") }
            if type.conforms(to: .heic) { return ("heic", "image/heic") }
            if type.conforms(to: .heif) { return ("heif", "image/heif") }
            if type.conforms(to: .gif) { return ("gif", "image/gif") }
            if type.conforms(to: .webP) { return ("webp", "image/webp") }
            if type.conforms(to: .jpeg) { return ("jpg", "image/jpeg") }
        }
        if let first = types.first,
           let ext = first.preferredFilenameExtension,
           let mime = first.preferredMIMEType {
            return (ext, mime)
        }
        return ("jpg", "image/jpeg")
    }
}

#if os(iOS)
/// Wraps UIImagePickerController(.camera) — PhotosPicker/PHPicker can only
/// pick existing library assets, not drive a live camera capture.
private struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onCapture: (UIImage) -> Void
        init(onCapture: @escaping (UIImage) -> Void) { self.onCapture = onCapture }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                onCapture(image)
            }
            picker.dismiss(animated: true)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}

/// Wraps UIDocumentPickerViewController — the Files-app document browser.
/// `asCopy: true` copies the picked file into a location this app can read
/// without holding onto a security-scoped bookmark, matching how the camera/
/// photo-library paths above already just work with a plain local file URL.
private struct DocumentPicker: UIViewControllerRepresentable {
    let onPicked: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        var types: [UTType] = [.pdf, .plainText, .rtf]
        if let doc = UTType(filenameExtension: "doc") { types.append(doc) }
        if let docx = UTType(filenameExtension: "docx") { types.append(docx) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: (URL) -> Void
        init(onPicked: @escaping (URL) -> Void) { self.onPicked = onPicked }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPicked(url) }
        }
    }
}
#endif

/// Requests when-in-use location authorization and a single fix, then hands
/// it back via completion. Conforms to `ObservableObject` so SwiftUI owns a
/// single stable instance via `@StateObject`.
private final class ChattyLocationFetcher: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var completion: ((CLLocation?) -> Void)?

    func requestLocation(completion: @escaping (CLLocation?) -> Void) {
        self.completion = completion
        manager.delegate = self
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            completion(nil)
            self.completion = nil
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            completion?(nil)
            completion = nil
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        completion?(locations.first)
        completion = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        completion?(nil)
        completion = nil
    }
}
