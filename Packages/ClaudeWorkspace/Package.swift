// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ClaudeWorkspace",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "ClaudeWorkspace", targets: ["ClaudeWorkspace"]),
    .library(name: "StatsSnapshot", targets: ["StatsSnapshot"])
  ],
  dependencies: [
    .package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.11.0")
  ],
  targets: [
    .target(name: "ClaudeWorkspace", dependencies: [.product(name: "ClaudeEngine", package: "ClaudeEngine"), "StatsSnapshot"]),
    // What the desktop widgets draw; Foundation only, so the widget extension links nothing else.
    .target(name: "StatsSnapshot"),
    .testTarget(name: "ClaudeWorkspaceTests", dependencies: ["ClaudeWorkspace"], resources: [.copy("Fixtures")])
  ],
  swiftLanguageModes: [.v6]
)
