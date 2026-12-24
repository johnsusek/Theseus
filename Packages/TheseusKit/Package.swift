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
    .library(name: "Usage", targets: ["Usage"]),
    .library(name: "ConversationKit", targets: ["ConversationKit"]),
    .library(name: "TheseusApp", targets: ["TheseusApp"]),
    .library(name: "AppletConversations", targets: ["AppletConversations"]),
    .library(name: "WidgetViews", targets: ["WidgetViews"])
  ],
  dependencies: [
    .package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.17.1"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2"),
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.4"),
    .package(url: "https://github.com/johnsusek/FolderKit", exact: "0.5.0"),
    .package(url: "https://github.com/johnsusek/TabKit", exact: "0.3.5"),
    .package(url: "https://github.com/johnsusek/swift-markdown-engine", exact: "0.16.0-theseus.5"),
    .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.5.0")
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
    // AppKit components that know no feature of the app.
    .target(
      name: "TheseusUI",
      dependencies: [
        "ClaudeWorkspace", "StatsSnapshot", "TheseusCore", "TheseusRenderer", "Usage", .product(name: "ClaudeEngine", package: "ClaudeEngine"), .product(name: "TabKit", package: "TabKit"),
        .product(name: "MarkdownEngine", package: "swift-markdown-engine"), .product(name: "MarkdownEngineCodeBlocks", package: "swift-markdown-engine")
      ],
      resources: [.process("Components.xcstrings"), .process("Markdown/GitHubEmoji.json"), .process("Markdown/Gemoji-LICENSE.txt")]
    ),
    // A conversation's transcript, prompt and history page, drawn for whatever window hosts it through `ConversationHost`.
    .target(
      name: "ConversationKit",
      dependencies: ["ClaudeWorkspace", "TheseusCore", "TheseusRenderer", "TheseusStorage", "TheseusUI", .product(name: "ClaudeEngine", package: "ClaudeEngine")],
      resources: [.process("Localizable.xcstrings"), .process("Widget/widget-host.css")]
    ),
    // Claude's page tools on a page that answers `ToolPage`, such as an applet's scene, and the tool helpers both processes' servers share.
    .target(name: "ToolPages", dependencies: ["ClaudeWorkspace", "TheseusCore", "TheseusUI", .product(name: "ClaudeEngine", package: "ClaudeEngine")]),
    // The app's windows and features; the app target adds only its delegate, the App Intent and Sparkle.
    .target(
      name: "TheseusApp",
      dependencies: [
        "ClaudeWorkspace", "ConversationKit", "StatsSnapshot", "TheseusCore", "TheseusRenderer", "TheseusStorage", "TheseusUI", "ToolPages", "Triggers", "Usage", .product(name: "ClaudeEngine", package: "ClaudeEngine"),
        .product(name: "FolderKit", package: "FolderKit"), .product(name: "SwiftTerm", package: "SwiftTerm"), .product(name: "TabKit", package: "TabKit")
      ],
      resources: [.process("Localizable.xcstrings"), .process("Browser/page-main.js"), .process("Browser/page-content.js"), .process("Widget/widget-guide.md")]
    ),
    // Runs the applets in the Dock from the agent, so they need no Theseus: their builds, data files, requests and versions.
    .target(name: "AppletHost", dependencies: ["ClaudeWorkspace", "TheseusCore", "TheseusStorage", "Triggers"]),
    // The Dock applets' Claude conversations in the agent: their workspace, panels, turns, triggers, tools and bundles.
    .target(
      name: "AppletConversations",
      dependencies: [
        "AppletHost", "ClaudeWorkspace", "ConversationKit", "TheseusCore", "TheseusStorage", "TheseusUI", "ToolPages", "Triggers", "Usage", .product(name: "ClaudeEngine", package: "ClaudeEngine")
      ],
      resources: [.process("Localizable.xcstrings"), .process("Resources/AppletGuide.md"), .process("Resources/AppletTemplate.icns")]
    ),
    // The views of the desktop widgets, which the widget extension links.
    .target(name: "WidgetViews", dependencies: ["StatsSnapshot"], resources: [.process("Widgets.xcstrings")]),
    // The applet kit's sources, built here only for its tests; Theseus.app embeds the framework project.yml builds from the same folder.
    .target(name: "TheseusAppletKit", dependencies: ["TheseusCore"], resources: [.process("Resources/Kit.xcstrings")]),
    // Transcript frames and builders the test targets share.
    .target(name: "TestSupport", dependencies: ["ClaudeWorkspace", "TheseusCore", .product(name: "ClaudeEngine", package: "ClaudeEngine")], path: "Tests/TestSupport"),
    .testTarget(name: "TheseusStorageTests", dependencies: ["TheseusStorage"]),
    .testTarget(name: "ClaudeWorkspaceTests", dependencies: ["ClaudeWorkspace"], resources: [.copy("Fixtures")]),
    .testTarget(name: "TheseusCoreTests", dependencies: ["TestSupport", "TheseusCore"], resources: [.copy("Fixtures")]),
    .testTarget(name: "TheseusRendererTests", dependencies: ["TheseusRenderer"]),
    .testTarget(name: "TriggersTests", dependencies: ["Triggers"]),
    .testTarget(name: "UsageTests", dependencies: ["ClaudeWorkspace", "Usage"]),
    .testTarget(name: "TheseusUITests", dependencies: ["TestSupport", "TheseusUI"]),
    .testTarget(name: "ConversationKitTests", dependencies: ["TestSupport", "ConversationKit"]),
    .testTarget(name: "ToolPagesTests", dependencies: ["ToolPages"]),
    .testTarget(name: "TheseusAppTests", dependencies: ["TestSupport", "TheseusApp"], exclude: ["Fixtures"]),
    .testTarget(name: "TheseusAppletKitTests", dependencies: ["TheseusApp", "TheseusAppletKit"]),
    .testTarget(name: "AppletHostTests", dependencies: ["AppletHost", "TheseusCore", "Triggers"]),
    .testTarget(name: "AppletConversationsTests", dependencies: ["AppletConversations", "TheseusCore"]),
    .testTarget(name: "WidgetViewsTests", dependencies: ["WidgetViews"])
  ],
  swiftLanguageModes: [.v6]
)
