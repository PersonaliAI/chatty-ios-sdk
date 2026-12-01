// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "ChattySDK",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [
        .library(name: "ChattySDK", targets: ["ChattySDK"]),
    ],
    dependencies: [
    ],
    targets: [
        .target(
            name: "ChattySDK",
            path: "Sources/ChattySDK",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "ChattySDKTests",
            dependencies: ["ChattySDK"],
            path: "Tests/ChattySDKTests"
        ),
    ]
)
