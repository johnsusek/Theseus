import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct SessionForgetTests {
  /// Stands in for the app's stores of tabs, drafts and attached paths.
  final class HeldState: SessionStateStore {
    var sessionIds: Set<String>
    var forgotten: [Set<String>] = []
    var forks: [[String]] = []

    init(_ sessionIds: Set<String>) { self.sessionIds = sessionIds }

    func forget(_ sessions: Set<String>) {
      forgotten.append(sessions)
      sessionIds.subtract(sessions)
    }

    func forked(_ source: String, as fork: String) { forks.append([source, fork]) }
  }

  let root = FileManager.default.temporaryDirectory.appending(path: "session-forget-\(UUID().uuidString)")
  var projectsDirectory: URL { root.appending(path: "projects") }
  var repo: URL { root.appending(path: "repo") }

  func makeWorkspace(executable: URL? = nil) throws -> Workspace {
    let script = try #require(Bundle.module.url(forResource: "fake_claude", withExtension: "py", subdirectory: "Fixtures"))
    try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    return Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: projectsDirectory, sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), installation: ClaudeInstallation(executable: executable ?? script, searchPath: "/usr/bin:/bin"), customModels: ModelServers())
  }

  func writeTranscript(_ id: String, folder: String = "-repo") throws {
    let directory = projectsDirectory.appending(path: folder)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let message: JSONValue = ["type": "user", "cwd": .string(repo.path), "timestamp": "2026-11-20T19:28:36.261Z", "message": ["role": "user", "content": "hi"]]
    let line = String(decoding: try JSONEncoder().encode(message), as: UTF8.self) + "\n"
    try line.write(to: directory.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
  }

  @Test func aReloadForgetsOnlyTheSessionsThatAreGone() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    try writeTranscript("kept")
    let workspace = try makeWorkspace()
    let blank = try await workspace.start(in: repo)
    let held = HeldState(["kept", blank.id, "gone"])
    workspace.sessionStores = held

    try await workspace.reload()

    #expect(held.forgotten == [["gone"]])
    #expect(held.sessionIds == ["kept", blank.id])
    try await workspace.close(blank)
  }

  @Test func aScanThatMissedAFolderOrFoundNothingForgetsNothing() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try makeWorkspace()
    let held = HeldState(["gone"])
    workspace.sessionStores = held

    try await workspace.reload()
    #expect(held.forgotten.isEmpty)

    try writeTranscript("kept")
    let locked = projectsDirectory.appending(path: "-locked")
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    try await workspace.reload()
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    #expect(workspace.unreadable.map(\.lastPathComponent) == ["-locked"])
    #expect(held.forgotten.isEmpty)

    try FileManager.default.removeItem(at: projectsDirectory)
    await #expect(throws: (any Error).self) { try await workspace.reload() }
    #expect(held.forgotten.isEmpty)
  }

  @Test func everyForkOfAListedSessionReachesTheStore() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try makeWorkspace()
    let held = HeldState([])
    workspace.sessionStores = held
    let source = try await workspace.start(in: repo)
    let lines: [JSONValue] = [
      ["type": "user", "uuid": "p1", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "First"]],
      ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": "One"]]]]
    ]
    let directory = projectsDirectory.appending(path: "-repo")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let text = try lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
    try text.write(to: directory.appending(path: "\(source.id).jsonl"), atomically: true, encoding: .utf8)

    let fork = try await workspace.fork(source, at: "a1")
    let latest = try await workspace.forkLatest(transcript: directory.appending(path: "\(source.id).jsonl"), in: repo, settings: source.settings)

    #expect(held.forks == [[source.id, fork.id]])
    for session in [source, fork, latest] { await session.live?.close() }
  }

  @Test func aFailedStartForgetsTheSession() async throws {
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch CocoaError.fileNoSuchFile {
      } catch {
        Issue.record(error)
      }
    }

    let workspace = try makeWorkspace(executable: root.appending(path: "missing"))
    let held = HeldState([])
    workspace.sessionStores = held

    await #expect(throws: (any Error).self) { try await workspace.start(in: repo) }
    #expect(held.forgotten.count == 1)
    #expect(held.forgotten.first?.count == 1)
  }
}
