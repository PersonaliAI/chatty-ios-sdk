<div align="center">

# Chatty iOS SDK

**Native SwiftUI chat UI + hardened `WKWebView` embed & LiveKit voice views for [Chatty](https://github.com/PersonaliAI/chatty).**

Drop a fully native, on-brand support chat (`ChattyChatView`, `ChattyLauncher`) or the full
hosted widget (`ChattyEmbedView`, `ChattyVoiceView`) into any iOS 15+ app in minutes. Includes
Keychain-backed credentialed identity (`POST /api/widget/identity` + `X-Chatty-Visitor`),
SSE streaming, push token registration, white-label theme support (`color_scheme`, `hide_branding`,
`show_sender_tag`), and an Apple App Store `PrivacyInfo.xcprivacy` manifest.

[![CI](https://github.com/PersonaliAI/chatty-ios-sdk/actions/workflows/ci.yml/badge.svg)](https://github.com/PersonaliAI/chatty-ios-sdk/actions/workflows/ci.yml)
[![SPM compatible](https://img.shields.io/badge/SPM-compatible-brightgreen.svg)](#install)
[![CocoaPods](https://img.shields.io/cocoapods/v/ChattySDK.svg)](https://cocoapods.org/pods/ChattySDK)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![iOS 15+](https://img.shields.io/badge/iOS-15%2B-lightgrey.svg?logo=apple&logoColor=white)](#requirements)
[![Stars](https://img.shields.io/github/stars/PersonaliAI/chatty-ios-sdk?style=social)](https://github.com/PersonaliAI/chatty-ios-sdk/stargazers)

[Install](#install) · [Quick start](#quick-start) · [Design gallery](#design-gallery) · [API reference](#api-reference) · [Example app](#example-app)

</div>

## LiveKit voice

Call `ChattyClient(botId: botId).createVoiceToken(sessionId:)` and connect the
returned token with the official LiveKit Swift client. `ChattyEmbedView`
already includes the complete widget voice UI and real-time transcript for
hosts that prefer zero native LiveKit setup.

For a standalone screen, use `ChattyVoiceView(botId:)`; it loads the same
official LiveKit UI in voice-only mode.

---

> [!NOTE]
> Developed and code-reviewed in an environment without an Xcode/swiftc toolchain, so changes
> are never compiled locally before pushing. [`ci.yml`](.github/workflows/ci.yml) runs
> `swift build` / `swift test` on real macOS runners on every push — check the badge above is
> green before relying on a pre-release build, and please open an issue if it isn't.

## Why this SDK

| | |
|---|---|
| **Native SwiftUI + Optional Hardened Embed** | `ChattyChatView` and `ChattyLauncher` render pure SwiftUI views; `ChattyEmbedView` and `ChattyVoiceView` provide origin-locked `WKWebView` parity when full web widget/voice UI is desired. |
| **Enterprise Security & App Store Ready** | Ships `PrivacyInfo.xcprivacy`, Keychain-backed credentialed sessions (`X-Chatty-Visitor`), verified JWT `identify()`, push registration, and strict URL scheme filtering. |
| **Matches your dashboard automatically** | Fetches the bot's theme (`color_scheme`, `hide_branding`, `show_sender_tag`, corner radii, launcher shape) and renders it automatically. |
| **Zero third-party dependencies** | Uses only Apple frameworks (`SwiftUI`, `PhotosUI`, `AVFoundation`, `WebKit`, `Security`, `Foundation`). |

## Install

### Swift Package Manager *(recommended)*

In Xcode: **File → Add Package Dependencies…** and enter:

```
https://github.com/PersonaliAI/chatty-ios-sdk
```

Or add it to `Package.swift` directly:

```swift
dependencies: [
    .package(url: "https://github.com/PersonaliAI/chatty-ios-sdk", from: "1.1.0")
]
```

<details>
<summary><strong>CocoaPods</strong></summary>

<br>

```ruby
pod 'ChattySDK', '~> 1.1.0'
```

</details>

## Quick start

Find your bot ID in the Chatty dashboard under **Embed & Integrate → iOS SDK**.

**Floating launcher** *(recommended)* — a button that expands into a chat sheet, the native
equivalent of the web widget's launcher:

```swift
import ChattySDK

struct RootView: View {
    var body: some View {
        ContentView()
            .overlay(ChattyLauncher(botId: "YOUR_BOT_ID"))
    }
}
```

**Embedded full-screen chat** — place it directly in your own navigation, e.g. as a "Support" tab:

```swift
import ChattySDK

struct SupportScreen: View {
    var body: some View {
        ChattyChatView(botId: "YOUR_BOT_ID")
    }
}
```

## Design gallery

The SDK ships all 10 Chatty widget designs as SwiftUI color/radius tokens, ported 1:1 from the
web widget's `globals.css`, so a native screen looks like whatever design is chosen in the
dashboard rather than one generic look. No configuration required — the SDK fetches the bot's
theme and resolves the matching token set automatically, including legacy `widget_style` IDs
from older presets.

| Design | Accent |
|---|---|
| `minimal` | ![#1c1a15](https://img.shields.io/badge/%20-1c1a15?style=flat-square&color=1c1a15) |
| `playful` | ![#ff8a5c](https://img.shields.io/badge/%20-ff8a5c?style=flat-square&color=ff8a5c) |
| `corporate` | ![#1c2e4a](https://img.shields.io/badge/%20-1c2e4a?style=flat-square&color=1c2e4a) |
| `dark-sleek` | ![#00e5c7](https://img.shields.io/badge/%20-00e5c7?style=flat-square&color=00e5c7) |
| `gradient-glow` | ![#a855f7](https://img.shields.io/badge/%20-a855f7?style=flat-square&color=a855f7) |
| `glassmorphism` | ![#8f6ff0](https://img.shields.io/badge/%20-8f6ff0?style=flat-square&color=8f6ff0) |
| `ecommerce` | ![#0f9d8c](https://img.shields.io/badge/%20-0f9d8c?style=flat-square&color=0f9d8c) |
| `healthcare-calm` | ![#6f9c7d](https://img.shields.io/badge/%20-6f9c7d?style=flat-square&color=6f9c7d) |
| `neubrutalism` | ![#ff3d67](https://img.shields.io/badge/%20-ff3d67?style=flat-square&color=ff3d67) |
| `luxury-editorial` | ![#161412](https://img.shields.io/badge/%20-161412?style=flat-square&color=161412) |

Font pairing (each web design uses a distinct Google Font) is intentionally out of scope for
this release; color, radius, and header/bubble treatment carry most of a design's identity.

## API reference

### `ChattyLauncher`

```swift
public init(
    botId: String,
    baseURL: String = chattyDefaultBaseURL,
    host: String? = nil,
    position: ChattyPosition = .bottomTrailing,
    color: Color? = nil,
    onNotificationBellPress: (() -> Void)? = nil,
    enableVoiceNotes: Bool = true,
    enableNotificationBell: Bool = true,
    enableLocationSharing: Bool = true
)
```

| Param | Description |
|---|---|
| `botId` | **Required.** Your bot's ID from the dashboard. |
| `baseURL` | Chatty backend base URL. Defaults to the production API. |
| `host` | Advisory only — sent to the backend but not used for access control. See [Notes](#notes). |
| `position` | `.bottomLeading` or `.bottomTrailing`. Default `.bottomTrailing`. |
| `color` | Overrides the launcher color. Defaults to the active design's accent color. |
| `onNotificationBellPress` | Forwarded to `ChattyChatView`'s header notification bell. See [Notes](#notes). |
| `enableVoiceNotes` | Forwarded to `ChattyChatView`. See [Permissions](#permissions). |
| `enableNotificationBell` | Forwarded to `ChattyChatView`. See [Permissions](#permissions). |
| `enableLocationSharing` | Forwarded to `ChattyChatView`. See [Permissions](#permissions). |

### `ChattyChatView`

```swift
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
)
```

| Param | Description |
|---|---|
| `botId` | **Required.** Your bot's ID from the dashboard. |
| `baseURL` | Chatty backend base URL. Defaults to the production API. |
| `host` | Advisory only — sent to the backend but not used for access control. See [Notes](#notes). |
| `onMessage` | Called for every inbound message — useful for unread badges or analytics. |
| `onNotificationBellPress` | Header notification-bell button tapped, after the OS permission prompt resolves. See [Notes](#notes). |
| `onClose` | Renders a close (✕) button in the header when set. `ChattyLauncher` passes this for you. |
| `enableVoiceNotes` | Default `true`. Set `false` to hide the composer's mic button — the SDK then never calls `AVAudioSession.requestRecordPermission` at all. See [Permissions](#permissions). |
| `enableNotificationBell` | Default `true`. Set `false` to hide the header's bell button — the SDK then never calls `UNUserNotificationCenter.requestAuthorization` at all. See [Permissions](#permissions). |
| `enableLocationSharing` | Default `true`. Set `false` to hide the attach menu's Location option — the SDK then never calls `CLLocationManager`'s authorization/location APIs at all. See [Permissions](#permissions). |

### Notes

<details open>
<summary><strong id="permissions">Permissions — what this SDK requests, and how to opt out</strong></summary>

<br>

As a Swift Package, this SDK can't embed its own Info.plist usage-description keys — your app's
Info.plist must declare them (see [Requirements](#requirements) below). But *when* the underlying
OS permission API actually fires is controlled entirely by this SDK, in direct response to a
specific button being tapped:

| API called | Risk | Used for | Requested when |
|---|---|---|---|
| `AVAudioSession.requestRecordPermission` | Dangerous (microphone) | Composer mic button → voice-note transcription | User taps the mic button, only if `enableVoiceNotes` (default `true`) |
| `UNUserNotificationCenter.requestAuthorization` | Sensitive (notifications) | Header bell button → local notification-permission ask | User taps the bell, only if `enableNotificationBell` (default `true`) |
| `CLLocationManager` authorization/location | Dangerous (location) | Attach menu's Location option → drops a Google Maps link into the composer text | User taps Location, only if `enableLocationSharing` (default `true`) |

Camera and Photo Library don't appear here because this SDK never calls their permission APIs
directly — `UIImagePickerController(sourceType: .camera)` and `PhotosPicker`/`PHPickerViewController`
trigger their own OS-managed prompts (or, for the photo picker, no prompt at all) when presented,
outside this SDK's control. Documents (`UIDocumentPickerViewController`) needs no permission or
Info.plist key at all — it's a sandboxed system file browser, iOS-only (no macOS equivalent is
wired up, same as Camera).

The SDK **never calls a permission API speculatively or on load** — only in direct response to
the matching button being tapped. If you don't want your app requesting mic access, notification
authorization, or location access through this SDK at all, set the matching `enable*` param to
`false`; the button disappears and the SDK will never touch that API. Your app remains free to
request `AVAudioSession`/`UNUserNotificationCenter`/`CLLocationManager` permission itself, on its
own schedule, for its own purposes — this SDK's opt-out only stops *this SDK* from requesting them.

If `enableVoiceNotes` is `false`, you can also drop `NSMicrophoneUsageDescription` from your own
Info.plist (nothing in the SDK will ever trigger the mic prompt to need it). Same for
`NSLocationWhenInUseUsageDescription` if `enableLocationSharing` is `false`.

</details>

<details open>
<summary><strong>Security — <code>bot_id</code> and domain restriction</strong></summary>

<br>

`bot_id` is not a secret — it's extractable from any client, web or mobile. Domain restriction
(`allowed_domains` in the dashboard) is enforced by the backend as a **rate-limit tier**, not a
hard reject: verified web traffic gets 30 msgs/60s per bot+IP, everything else (including all
mobile SDK traffic — there's no way for a native app to obtain a "verified" token the way a
browser's `Referer` allows) gets throttled to 5 msgs/120s. The `host` param this SDK sends is
advisory only and isn't used for access control. If your bot is mobile-primary, leave
`allowed_domains` empty to get the normal 30/60s tier instead.

</details>

<details>
<summary><strong>Notification bell — what it does and doesn't do</strong></summary>

<br>

Tapping it requests the OS notification permission and then calls `onNotificationBellPress`.
That's as far as this SDK goes — actually *delivering* a push when a reply arrives while the app
is backgrounded needs APNs (or a wrapper like OneSignal) wired up at the app level: register the
device token, send it to your backend, store it against the session/user, and have the backend
call APNs when a message lands for a session that isn't actively polling. None of that exists
yet — it's backend work in `chatty-backend`.

</details>

- Lead capture and meeting booking happen conversationally (the assistant decides to ask/act) —
  there's no separate REST call to trigger them from the SDK.
- Polling for human-agent takeover messages runs every 4s while `ChattyChatView` is active,
  matching the web widget's behavior.
- Conversation history is persisted locally (`UserDefaults`), mirroring the web widget's
  `localStorage` cache, so a returning user sees their prior messages.

## Example app

[`Example/ChattySDKExample.xcodeproj`](Example) is a minimal, runnable SwiftUI app demonstrating
both integration styles side by side. Open it in Xcode (it resolves `ChattySDK` as a local Swift
Package pointing at the repo root) and run on a simulator to try the floating launcher and the
embedded full-screen chat against a live demo bot.

## Requirements

- iOS 15+ (macOS 13+ for the library target)
- Swift 5.7+, SwiftUI
- Uses `async`/`await`, `@StateObject` — no third-party dependencies
- **Add these keys to your app's `Info.plist`** to use the composer's mic, camera, and
  attach-menu Location button (a library target can't inject `Info.plist` entries — this has to
  be in the consuming app):

  ```xml
  <key>NSMicrophoneUsageDescription</key>
  <string>Used to record voice messages in chat.</string>
  <key>NSCameraUsageDescription</key>
  <string>Used to attach photos in chat.</string>
  <key>NSLocationWhenInUseUsageDescription</key>
  <string>Used to share your location in chat.</string>
  ```

  Without these, tapping the mic/camera silently does nothing (iOS kills the process on
  a missing usage string rather than showing an error).

---

<div align="center">

**[Contributing](CONTRIBUTING.md)** — bug reports, design-parity fixes, and PRs are welcome.

Licensed under [MIT](LICENSE) © PersonaliAI

</div>
