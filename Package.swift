// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Swift Build (default in SwiftPM 6.4) sometimes omits the Swift Testing macro plugin path
// for test targets when building with Command Line Tools only, failing with
// "plugin for module 'TestingMacros' not found". Pass it explicitly. See CLAUDE.md.
let testingPluginPath = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingPluginPath)
    ? [.unsafeFlags(["-plugin-path", testingPluginPath])]
    : []

// Feature modules depend only on Core, never on each other.
let package = Package(
    name: "FastUtils",
    defaultLocalization: "ru",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "FastUtils", targets: ["FastUtilsApp"]),
    ],
    targets: [
        .executableTarget(
            name: "FastUtilsApp",
            dependencies: ["Core", "FeatureOCR", "FeatureTranslate", "FeatureClipboard", "FeatureText", "FeatureColor", "FeatureScreenshot", "FeatureNotifications"]
        ),
        .target(name: "Core"),
        .target(name: "FeatureOCR", dependencies: ["Core"]),
        .target(name: "FeatureTranslate", dependencies: ["Core"]),
        .target(name: "FeatureClipboard", dependencies: ["Core"]),
        .target(name: "FeatureText", dependencies: ["Core"]),
        .target(name: "FeatureColor", dependencies: ["Core"]),
        .target(name: "FeatureScreenshot", dependencies: ["Core"]),
        .target(name: "FeatureNotifications", dependencies: ["Core"]),

        .testTarget(name: "CoreTests", dependencies: ["Core"], swiftSettings: testSettings),
        .testTarget(name: "FeatureOCRTests", dependencies: ["FeatureOCR"], swiftSettings: testSettings),
        .testTarget(name: "FeatureTranslateTests", dependencies: ["FeatureTranslate"], swiftSettings: testSettings),
        .testTarget(name: "FeatureClipboardTests", dependencies: ["FeatureClipboard"], swiftSettings: testSettings),
        .testTarget(name: "FeatureTextTests", dependencies: ["FeatureText"], swiftSettings: testSettings),
        .testTarget(name: "FeatureColorTests", dependencies: ["FeatureColor"], swiftSettings: testSettings),
        .testTarget(name: "FeatureScreenshotTests", dependencies: ["FeatureScreenshot"], swiftSettings: testSettings),
        .testTarget(name: "FeatureNotificationsTests", dependencies: ["FeatureNotifications"], swiftSettings: testSettings),
        // Whole-app checks: links between features, localization of every source file.
        .testTarget(name: "AppTests", dependencies: ["FastUtilsApp"], swiftSettings: testSettings),
    ]
)
