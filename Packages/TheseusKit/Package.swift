// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TheseusKit",
  defaultLocalization: "en",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TheseusStorage", targets: ["TheseusStorage"]),
    .library(name: "ClaudeWorkspace", targets: ["ClaudeWorkspace"]),
    .library(name: "TheseusCore", targets: ["TheseusCore"]),
    .library(name: "TheseusRenderer", targets: ["TheseusRenderer"]),
    .library(name: "Triggers", targets: ["Triggers"]),
    .library(name: "StatsSnapshot", targets: ["StatsSnapshot"]),
    .library(name: "Usage", targets: ["Usage"])
  ],
  dependencies: [
    .package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.15.0"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2")
  ],
  targets: [
    // Where Theseus keeps its files and how it reads and writes them; Foundation only, so every process and extension can link it.
    .target(name: "TheseusStorage"),
    .target(name: "ClaudeWorkspace", dependencies: [.product(name: "ClaudeEngine", package: "ClaudeEngine"), .product(name: "Subprocess", package: "swift-subprocess"), "TheseusStorage"]),
    // The account's plan usage and credits, their history on disk and the widgets' curves drawn from it, for the app and the agent.
    .target(name: "Usage", dependencies: [.product(name: "ClaudeEngine", package: "ClaudeEngine"), .product(name: "Subprocess", package: "swift-subprocess"), "StatsSnapshot", "TheseusStorage"]),
    // Theseus's logic that needs no UI framework, so it builds and tests without the app.
    .target(name: "TheseusCore", dependencies: ["ClaudeWorkspace", "TheseusStorage", "PinnedHTTPS", .product(name: "ClaudeEngine", package: "ClaudeEngine"), .product(name: "Subprocess", package: "swift-subprocess")], resources: [.process("Localizable.xcstrings")]),
    .target(name: "PinnedHTTPS", linkerSettings: [.linkedLibrary("curl")]),
    .target(name: "TheseusRenderer", dependencies: ["TheseusCore", "TheseusStorage", .product(name: "ClaudeEngine", package: "ClaudeEngine")], resources: [.process("Highlight"), .process("Localizable.xcstrings")]),
    // Trigger files and schedules, shared by the app and the agent.
    .target(name: "Triggers", dependencies: ["TheseusStorage"], resources: [.process("Localizable.xcstrings")]),
    // What the desktop widgets draw; Foundation and TheseusStorage only, so the widget extension links nothing else.
    .target(name: "StatsSnapshot", dependencies: ["TheseusStorage"]),
    .testTarget(name: "TheseusStorageTests", dependencies: ["TheseusStorage"]),
    .testTarget(name: "ClaudeWorkspaceTests", dependencies: ["ClaudeWorkspace"], resources: [.copy("Fixtures")]),
    .testTarget(name: "TheseusCoreTests", dependencies: ["TheseusCore"], resources: [.copy("Fixtures")]),
    .testTarget(name: "TheseusRendererTests", dependencies: ["TheseusRenderer"]),
    .testTarget(name: "TriggersTests", dependencies: ["Triggers"]),
    .testTarget(name: "UsageTests", dependencies: ["ClaudeWorkspace", "Usage"])
  ],
  swiftLanguageModes: [.v6]
)
