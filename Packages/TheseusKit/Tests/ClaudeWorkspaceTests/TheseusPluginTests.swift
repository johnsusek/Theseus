import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct TheseusPluginTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "plugin-\(UUID().uuidString)")

  func launcher() -> Launcher {
    let index = SessionIndex(scope: .everything, projectsDirectory: root.appending(path: "projects"), desktopSessionsDirectory: root.appending(path: "desktop"), summaryCache: nil)
    return Launcher(index: index, history: HistoryStore(index: index), records: RecordStore(directory: root.appending(path: "records")), customModels: ModelServers(), installation: nil, scratchDirectory: root.appending(path: "Scratch"), sessionsDirectory: root.appending(path: "sessions"))
  }

  @Test func theBundleHoldsTheManifestAndBothSkills() throws {
    let folder = try #require(TheseusPlugin.folder)

    for path in [".claude-plugin/plugin.json", "skills/mac-assed-mac-app/SKILL.md", "skills/mac-assed-mac-app/sketch-template.swift", "skills/applet-design/SKILL.md"] {
      #expect(FileManager.default.fileExists(atPath: folder.appending(path: path).path), "\(path) is missing")
    }
  }

  @Test func theAppletRulesLeaveOutTheFrontmatter() {
    #expect(TheseusPlugin.appletDesign.hasPrefix("# Mac conventions for applets"))
  }

  @Test func everyLaunchLoadsThePluginAndReadsItWithoutAsking() throws {
    let folder = try #require(TheseusPlugin.folder)
    let session = Session(id: "plain", workingDirectory: URL(filePath: "/tmp/repo"), updatedAt: .now)
    let options = try launcher().launchOptions(for: session) { _ in }
    let index = try #require(options.extraArguments.firstIndex(of: "--plugin-dir"))

    #expect(options.extraArguments[index + 1] == folder.path)
    // A rule path starting `//` is absolute; one starting `/` is relative to the project.
    #expect(options.allowedTools.contains("Read(//\(folder.path.dropFirst())/**)"))
  }

  @Test func aLeanLaunchLeavesThePluginOut() throws {
    let session = Session(id: "lean", workingDirectory: URL(filePath: "/tmp/repo"), updatedAt: .now)
    let options = try launcher().launchOptions(for: session) { $0.environment["CLAUDE_CODE_SIMPLE"] = "1" }

    #expect(!options.extraArguments.contains("--plugin-dir"))
    #expect(!options.allowedTools.contains { $0.hasPrefix("Read(") })
  }

  @Test func aConfinedLaunchLeavesThePluginOut() throws {
    let confined = launcher()
    confined.confinement = { _ in { $0.restricted = true } }
    let session = Session(id: "confined", workingDirectory: URL(filePath: "/tmp/applet"), updatedAt: .now)
    let options = try confined.launchOptions(for: session) { _ in }

    #expect(options.restricted)
    #expect(!options.extraArguments.contains("--plugin-dir"))
    #expect(!options.allowedTools.contains { $0.hasPrefix("Read(") })
  }
}
