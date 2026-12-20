// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "vmax",
  platforms: [.macOS(.v15)],
  targets: [
    .executableTarget(name: "vmax", path: "Sources/vmax")
  ]
)
