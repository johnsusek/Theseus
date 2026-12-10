// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ClaudeWorkspace",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "ClaudeWorkspace", targets: ["ClaudeWorkspace"])
  ],
  dependencies: [
    .package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.10.0")
  ],
  targets: [
    .target(name: "ClaudeWorkspace", dependencies: [.product(name: "ClaudeEngine", package: "ClaudeEngine")]),
    .testTarget(name: "ClaudeWorkspaceTests", dependencies: ["ClaudeWorkspace"], resources: [.copy("Fixtures")])
  ],
  swiftLanguageModes: [.v6]
)
