@testable import ClaudeWorkspace
import Foundation
import Testing

struct WrittenFileTests {
  @Test func editsPredictTheWholeFileAndRejectRaces() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "VerifiedWrites-\(UUID().uuidString)", directoryHint: .isDirectory)
    let file = directory.appending(path: "applets/Test/Main.swift")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }

    let write = try #require(WrittenFile(name: "Write", input: ["file_path": .string(file.path), "content": "one two"], directory: directory))
    #expect(write.original == nil)
    #expect(write.verify() == nil)
    try Data("one two".utf8).write(to: file)
    #expect(write.verify() != nil)

    let edit = try #require(WrittenFile(name: "Edit", input: ["file_path": .string(file.path), "old_string": "one", "new_string": "three"], directory: directory))
    #expect(edit.original == write.expected)
    try Data("three external".utf8).write(to: file)
    #expect(edit.verify() == nil)
    try Data("three two".utf8).write(to: file)
    #expect(edit.verify() != nil)
    #expect(WrittenFile(name: "Edit", input: ["file_path": .string(file.path)], directory: directory) == nil)
    #expect(WrittenFile(name: "mcp__txt__search_read_edit_files", input: ["spec": .string("@@ write \(file.path)\nunknown")], directory: directory) == nil)
  }

  @Test func aRelativePathInAWorktreeNamesNoFile() {
    let project = URL(filePath: "/a/project", directoryHint: .isDirectory)
    let worktree = project.appending(path: ".claude/worktrees/fix", directoryHint: .isDirectory)
    let relative = "Applet/Main.swift"

    #expect(WrittenFile.url(relative, in: project)?.path == "/a/project/Applet/Main.swift")
    #expect(WrittenFile.url(relative, in: worktree) == nil)
    #expect(WrittenFile.url("/b/Main.swift", in: worktree)?.path == "/b/Main.swift")
  }
}
