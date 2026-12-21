import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct RecordStoreTests {
  let directory = FileManager.default.temporaryDirectory.appending(path: "record-store-\(UUID().uuidString)")

  func session(_ id: String) -> Session { Session(id: id, workingDirectory: URL(filePath: "/tmp/repo"), updatedAt: .now) }

  @Test func changesReachANewStoreAndItsSessions() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let first = RecordStore(directory: directory)
    let session = session("a")
    try first.rename(session, to: "Mine")
    try first.setPinned(session, true)
    try first.changeSettings(of: session) { $0.model = "opus" }
    try first.setBranch("prompt", of: session)
    try first.setTranscriptLevel(2, of: session)
    #expect(session.appTitle == "Mine")
    #expect(session.isPinned)
    #expect(session.transcriptLevel == 2)

    let reloaded = self.session("a")
    RecordStore(directory: directory).apply(to: reloaded)
    #expect(reloaded.appTitle == "Mine")
    #expect(reloaded.isPinned)
    #expect(reloaded.settings.model == "opus")
    #expect(reloaded.branch == "prompt")
    #expect(reloaded.transcriptLevel == 2)
    #expect(try Workspace.titles(in: directory) == ["a": "Mine"])
  }

  @Test func unreadableRecordsBlockChangesAndForgetting() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let original = Data(#"{"a": {"isPinned": "yes"}}"#.utf8)
    let file = directory.appending(path: "records.json")
    try original.write(to: file)

    let store = RecordStore(directory: directory)
    let session = session("a")
    #expect(store.recordsError != nil)
    #expect(throws: (any Error).self) { try store.rename(session, to: "Mine") }
    #expect(session.appTitle == nil)
    try store.forget(["a"])
    #expect(try Data(contentsOf: file) == original)
  }

  @Test func forgettingDropsOnlyTheRecordsAsked() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let store = RecordStore(directory: directory)
    try store.setPinned(session("a"), true)
    try store.setPinned(session("b"), true)
    try store.forget(["a", "missing"])
    #expect(store.sessionIds == ["b"])

    let reloaded = RecordStore(directory: directory)
    let kept = session("b")
    let dropped = session("a")
    reloaded.apply(to: kept)
    reloaded.apply(to: dropped)
    #expect(kept.isPinned)
    #expect(!dropped.isPinned)
  }

  @Test func deletingAFolderUnfilesItsSessions() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let store = RecordStore(directory: directory)
    let project = Project(path: URL(filePath: "/tmp/repo"))
    let filed = session("a")
    project.sessions = [filed, session("b")]
    let docs = try store.createFolder(in: project, named: "Docs")
    _ = try store.createFolder(in: project, named: "Bugs")
    try store.setFolder(docs.id, for: [filed])
    #expect(filed.folderId == docs.id)

    try store.deleteFolder(docs.id, in: project)
    #expect(project.folders.map(\.name) == ["Bugs"])
    #expect(filed.folderId == nil)

    let reloaded = Project(path: project.path)
    RecordStore(directory: directory).applyFolders(to: reloaded)
    #expect(reloaded.folders.map(\.name) == ["Bugs"])
  }
}
