import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct HistoryStoreTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "history-store-\(UUID().uuidString)")
  var projectsDirectory: URL { root.appending(path: "projects") }

  /// An index holding one session per id, each with a transcript of one prompt.
  func makeIndex(_ ids: [String]) async throws -> SessionIndex {
    let directory = projectsDirectory.appending(path: "-tmp-repo")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    for id in ids {
      let prompt: JSONValue = ["type": "user", "uuid": .string("prompt-\(id)"), "cwd": "/tmp/repo", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Remember this"]]
      try (String(decoding: try JSONEncoder().encode(prompt), as: UTF8.self) + "\n").write(to: directory.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
    }

    let index = SessionIndex(projectsDirectory: projectsDirectory, desktopSessionsDirectory: root.appending(path: "desktop"), summaryCache: nil)
    _ = index.merge(try await index.scan())
    return index
  }

  func until(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition())
  }

  @Test func keepsOneDeferredHistoryAndDropsTheOneBefore() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let index = try await makeIndex(["first", "second"])
    let history = HistoryStore(index: index)
    let first = try #require(index.sessions["first"])
    let second = try #require(index.sessions["second"])
    try await history.load(first)
    try await history.load(second)
    #expect(first.transcript.messages.compactMap(\.uuid) == ["prompt-first"])

    history.deferRelease(first)
    history.deferRelease(second)
    try await until { first.transcript.messages.isEmpty }
    #expect(first.firstPrompt == "Remember this")
    #expect(!second.transcript.messages.isEmpty)

    history.retain(second)
    await history.releaseHidden(second)
    #expect(!second.transcript.messages.isEmpty)

    await history.release(second)
    #expect(second.transcript.messages.isEmpty)

    history.retain(second)
    try await history.load(second)
    #expect(second.transcript.messages.compactMap(\.uuid) == ["prompt-second"])
  }

  @Test func snapshotLeavesAnUnreadHistoryUnread() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let index = try await makeIndex(["only"])
    let history = HistoryStore(index: index)
    let session = try #require(index.sessions["only"])

    let snapshot = try await history.snapshot(session)
    #expect(snapshot.messages.compactMap(\.uuid) == ["prompt-only"])
    #expect(session.historyLoad == nil)
    #expect(session.transcript.messages.isEmpty)
  }

  @Test func aResetOutrunsAReadInFlight() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let index = try await makeIndex(["only"])
    let history = HistoryStore(index: index)
    let session = try #require(index.sessions["only"])
    let file = try #require(session.transcriptFile)

    let read = history.read(session, from: file)
    history.reset(session, to: Transcript())
    try await read.value
    #expect(session.transcript.messages.isEmpty)
    try await history.load(session)
    #expect(session.transcript.messages.isEmpty)
  }
}
