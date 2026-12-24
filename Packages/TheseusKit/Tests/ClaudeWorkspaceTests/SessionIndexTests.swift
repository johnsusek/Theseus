import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct SessionIndexTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "session-index-\(UUID().uuidString)")
  var projectsDirectory: URL { root.appending(path: "projects") }

  func makeIndex() -> SessionIndex { SessionIndex(scope: .everything, projectsDirectory: projectsDirectory, desktopSessionsDirectory: root.appending(path: "desktop"), summaryCache: nil) }

  func writeTranscript(_ id: String, folder: String, cwd: String) throws {
    let directory = projectsDirectory.appending(path: folder)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let line: JSONValue = ["type": "user", "cwd": .string(cwd), "gitBranch": "main", "timestamp": "2026-11-20T19:28:36.261Z", "message": ["role": "user", "content": "hi"]]
    try (String(decoding: try JSONEncoder().encode(line), as: UTF8.self) + "\n").write(to: directory.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
  }

  @Test func scanFindsTranscriptsAndMergeDropsTheGoneOnes() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", cwd: "/tmp/repo")
    try writeTranscript("b", folder: "-tmp-repo--claude-worktrees-feat", cwd: "/tmp/repo/.claude/worktrees/feat")

    let index = makeIndex()
    let first = try await index.scan()
    #expect(first.onDisk == ["a", "b"])
    #expect(first.unlisted.isEmpty)
    #expect(index.merge(first) == ["a", "b"])
    #expect(index.sessions["b"]?.worktree == "feat")
    #expect(index.sessions["b"]?.gitBranch == "main")
    let kept = try #require(index.sessions["a"])

    try FileManager.default.removeItem(at: projectsDirectory.appending(path: "-tmp-repo--claude-worktrees-feat"))
    #expect(index.merge(try await index.scan()) == ["a"])
    #expect(index.sessions["b"] == nil)
    #expect(index.sessions["a"] === kept)
  }

  @Test func discoverAddsOnlyNewTranscripts() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", cwd: "/tmp/repo")

    let index = makeIndex()
    #expect(await index.discover(skipping: []))
    #expect(!(await index.discover(skipping: [])))

    try writeTranscript("b", folder: "-tmp-other", cwd: "/tmp/other")
    #expect(await index.discover(skipping: []))
    #expect(index.sessions["b"]?.workingDirectory.path == "/tmp/other")
  }

  @Test func aSessionWithNoTranscriptOrProcessLeavesOnTheNextScan() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
    let index = makeIndex()
    index.insert(Session(id: "started", workingDirectory: URL(filePath: "/tmp/repo"), updatedAt: .now))
    #expect(index.sessions["started"] != nil)

    let scan = try await index.scan()
    #expect(scan.added.isEmpty)
    #expect(index.merge(scan).isEmpty)
    #expect(index.sessions.isEmpty)
  }
}
