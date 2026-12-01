Pod::Spec.new do |s|
  s.name             = "ChattySDK"
  s.version          = "1.2.0"
  s.summary          = "Official iOS SDK for Chatty AI chatbots — native SwiftUI chat plus hardened WebKit embed & voice views."
  s.description      = <<-DESC
    Official iOS and macOS SDK for Chatty. Provides native SwiftUI chat UI
    (ChattyLauncher and ChattyChatView) with SSE token streaming, Keychain-backed
    credentialed visitor identity, media/voice uploads, push token registration,
    feedback/CSAT APIs, and paid white-label theming, alongside optional hardened
    WebKit views (ChattyEmbedView and ChattyVoiceView) for full widget/LiveKit
    voice parity.
  DESC
  s.homepage         = "https://github.com/PersonaliAI/chatty-ios-sdk"
  s.license          = { :type => "MIT", :file => "LICENSE" }
  s.author           = { "Damayantha" => "damayanthakat@gmail.com" }
  s.source           = { :git => "https://github.com/PersonaliAI/chatty-ios-sdk.git", :tag => "v#{s.version}" }

  s.ios.deployment_target = "15.0"
  s.osx.deployment_target = "13.0"
  s.swift_version    = "5.7"

  s.source_files     = "Sources/ChattySDK/**/*.swift"
  s.resource_bundles = {
    "ChattySDK_Privacy" => ["Sources/ChattySDK/PrivacyInfo.xcprivacy"]
  }
  s.frameworks       = "SwiftUI", "PhotosUI", "WebKit", "AVFoundation", "CoreLocation", "UserNotifications", "Security"
end
