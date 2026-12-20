import Foundation
import Testing
@testable import ClaudeWorkspace

struct ProjectNotesTests {
  @Test func namesFoldersAfterProjectsAndNumbersASharedName() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "notes-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let notes = ProjectNotes(root: root)
    let first = URL(filePath: "/Users/me/Code/App")
    let second = URL(filePath: "/Users/me/Repos/app")

    #expect(try notes.existingFolder(for: first) == nil)
    #expect(!FileManager.default.fileExists(atPath: root.path))

    let folder = try notes.folder(for: first)
    #expect(folder.path == root.appending(path: "App").path)
    #expect(FileManager.default.fileExists(atPath: folder.path))
    #expect(try notes.folder(for: first).path == folder.path)
    #expect(try notes.existingFolder(for: first)?.path == folder.path)
    // The volume ignores case, so a second project of the same name in another case gets a folder of its own.
    #expect(try notes.folder(for: second).path == root.appending(path: "app-2").path)
    #expect(try notes.existingFolder(for: URL(filePath: "/Users/me/Code/Other")) == nil)
  }

  @Test func adoptsAFolderAlreadyThereUnderTheProjectsName() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "notes-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let moved = root.appending(path: "App/plan.md")
    try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("plan".utf8).write(to: moved)

    let folder = try ProjectNotes(root: root).folder(for: URL(filePath: "/Users/me/Code/App"))
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "plan.md").path))
  }

  @Test func leavesAnUnreadableIndexAlone() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "notes-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: root.appending(path: "index.json"))

    #expect(throws: (any Error).self) { try ProjectNotes(root: root).folder(for: URL(filePath: "/Users/me/Code/App")) }
    #expect(try String(contentsOf: root.appending(path: "index.json"), encoding: .utf8) == "not json")
  }
}
