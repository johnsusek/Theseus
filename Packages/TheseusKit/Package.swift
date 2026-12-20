// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TheseusKit",
  defaultLocalization: "en",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "ClaudeWorkspace", targets: ["ClaudeWorkspace"]),
    .library(name: "TheseusCore", targets: ["TheseusCore"]),
    .library(name: "TheseusRenderer", targets: ["TheseusRenderer"]),
    .library(name: "Triggers", targets: ["Triggers"]),
    .library(name: "StatsSnapshot", targets: ["StatsSnapshot"])
  ],
  dependencies: [
    .package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.15.0"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2")
  ],
  targets: [
    .target(name: "ClaudeWorkspace", dependencies: [.product(name: "ClaudeEngine", package: "ClaudeEngine"), .product(name: "Subprocess", package: "swift-subprocess"), "StatsSnapshot"]),
    // Theseus's logic that needs no UI framework, so it builds and tests without the app.
    .target(name: "TheseusCore", dependencies: ["ClaudeWorkspace", "PinnedHTTPS", .product(name: "ClaudeEngine", package: "ClaudeEngine"), .product(name: "Subprocess", package: "swift-subprocess")], resources: [.process("Localizable.xcstrings")]),
    .target(name: "PinnedHTTPS", linkerSettings: [.linkedLibrary("curl")]),
    .target(name: "TheseusRenderer", dependencies: ["TheseusCore", .product(name: "ClaudeEngine", package: "ClaudeEngine")], resources: [.process("Highlight"), .process("Localizable.xcstrings")]),
    // Trigger files and schedules, shared by the app and the agent.
    .target(name: "Triggers", resources: [.process("Localizable.xcstrings")]),
    // What the desktop widgets draw; Foundation only, so the widget extension links nothing else.
    .target(name: "StatsSnapshot"),
    .testTarget(name: "ClaudeWorkspaceTests", dependencies: ["ClaudeWorkspace"], resources: [.copy("Fixtures")]),
    .testTarget(name: "TheseusCoreTests", dependencies: ["TheseusCore"]),
    .testTarget(name: "TheseusRendererTests", dependencies: ["TheseusRenderer"]),
    .testTarget(name: "TriggersTests", dependencies: ["Triggers"])
  ],
  swiftLanguageModes: [.v6]
)
