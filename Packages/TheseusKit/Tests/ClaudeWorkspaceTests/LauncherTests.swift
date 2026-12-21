import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct LauncherTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "launcher-\(UUID().uuidString)")
  var projectsDirectory: URL { root.appending(path: "projects") }
  var recordsDirectory: URL { root.appending(path: "records") }

  struct Refused: Error {}

  func makeLauncher(_ index: SessionIndex, records: RecordStore) -> Launcher {
    Launcher(index: index, history: HistoryStore(index: index), records: records, customModels: ModelServers(), usage: AccountUsage(historyFile: root.appending(path: "usage.jsonl")) { 0 }, installation: nil, notes: nil, scratchDirectory: recordsDirectory.appending(path: "Scratch"), sessionsDirectory: root.appending(path: "sessions"))
  }

  @Test func aRefusedLaunchLeavesNoSessionOrRecord() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let index = SessionIndex(projectsDirectory: projectsDirectory, desktopSessionsDirectory: root.appending(path: "desktop"), summaryCache: nil)
    let records = RecordStore(directory: recordsDirectory)
    let launcher = makeLauncher(index, records: records)
    var rebuilds = 0
    launcher.rebuild = { rebuilds += 1 }
    launcher.authorizeLaunch = { _ in throw Refused() }

    await #expect(throws: Refused.self) {
      try await launcher.start(in: root, parent: nil, folderId: nil, settings: SessionSettings(model: "opus"), customModel: nil, configure: { _ in }, authorize: nil)
    }
    #expect(index.sessions.isEmpty)
    #expect(rebuilds == 0)
    #expect(!FileManager.default.fileExists(atPath: records.recordsURL.path))
  }

  @Test func ownersFollowRegistrations() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let folder = projectsDirectory.appending(path: "-tmp-repo")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let line: JSONValue = ["type": "user", "cwd": "/tmp/repo", "message": ["role": "user", "content": "hi"]]
    try (String(decoding: try JSONEncoder().encode(line), as: UTF8.self) + "\n").write(to: folder.appending(path: "a.jsonl"), atomically: true, encoding: .utf8)

    let index = SessionIndex(projectsDirectory: projectsDirectory, desktopSessionsDirectory: root.appending(path: "desktop"), summaryCache: nil)
    _ = index.merge(try await index.scan())
    let launcher = makeLauncher(index, records: RecordStore(directory: recordsDirectory))
    let session = try #require(index.sessions["a"])

    await launcher.reconcileOwners([SessionRegistration(pid: 7, sessionId: "a", status: "busy", entrypoint: "cli", startedAt: nil)], cutOff: [])
    #expect(session.owner == SessionOwner(pid: 7, status: "busy", entrypoint: "cli"))

    await launcher.reconcileOwners([], cutOff: [])
    #expect(session.owner == nil)
  }
}
