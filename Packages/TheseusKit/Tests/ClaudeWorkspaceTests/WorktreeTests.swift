import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

struct WorktreeTests {
  func git(_ arguments: String, in directory: URL) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "git " + arguments]
    process.currentDirectoryURL = directory
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "git \(arguments)")
  }

  @Test func listsAndRemovesClaudeWorktrees() async throws {
    let repository = FileManager.default.temporaryDirectory.appending(path: "repo-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: repository) } }
    try git("init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init", in: repository)
    try git("worktree add -q .claude/worktrees/probe -b worktree-probe", in: repository)
    try git("worktree lock --reason 'claude session probe (pid 999999 start now)' .claude/worktrees/probe", in: repository)
    try git("worktree add -q ../other-\(repository.lastPathComponent) -b other", in: repository)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: repository.deletingLastPathComponent().appending(path: "other-\(repository.lastPathComponent)")) } }

    let worktrees = try await ClaudeWorktree.list(in: repository)
    let probe = try #require(worktrees.first)

    #expect(worktrees.count == 1)
    #expect(probe.name == "probe")
    #expect(probe.branch == "worktree-probe")
    #expect(probe.lockReason?.contains("pid 999999") == true)
    #expect(!probe.isInUse)

    try await probe.removeIfUntouched(from: repository)
    #expect(try await ClaudeWorktree.list(in: repository).isEmpty)
    await #expect(throws: (any Error).self) { try await probe.removeIfUntouched(from: repository) }
  }

  @Test func splitsAWorktreeOfARepositoryBelowAClaudeFolder() throws {
    let found = try #require(ClaudePaths.worktree(of: URL(filePath: "/Users/me/.claude/.claude/worktrees/probe/Sources")))

    #expect(found.project.path == "/Users/me/.claude")
    #expect(found.name == "probe")
    #expect(ClaudePaths.worktree(of: URL(filePath: "/Users/me/.claude/skills/probe")) == nil)
    #expect(ClaudePaths.worktree(of: URL(filePath: "/repo/.claude/worktrees")) == nil)
  }

  @Test(arguments: ["touch untracked", "echo changed > tracked", "echo new > added && git add added", "git -c user.name=t -c user.email=t@t commit -q --allow-empty -m work"])
  func keepsAWorktreeWithWork(_ change: String) async throws {
    let repository = FileManager.default.temporaryDirectory.appending(path: "repo-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: repository) } }
    try git("init -q && touch tracked && git add tracked && git -c user.name=t -c user.email=t@t commit -q -m init", in: repository)
    try git("worktree add -q .claude/worktrees/probe -b worktree-probe", in: repository)
    let tree = repository.appending(path: ".claude/worktrees/probe")
    // The helper puts `git` in front, so a harmless git command leads the change.
    try git("status -s && " + change, in: tree)

    let probe = try #require(try await ClaudeWorktree.list(in: repository).first)
    await #expect(throws: ClaudeWorktree.Kept.self) { try await probe.removeIfUntouched(from: repository) }
    #expect(FileManager.default.fileExists(atPath: tree.path))
    #expect(try await ClaudeWorktree.list(in: repository).count == 1)
  }

  @Test func keepsIgnoredDraftBytes() async throws {
    let repository = FileManager.default.temporaryDirectory.appending(path: "repo-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: repository) } }
    try Data("notes/\n".utf8).write(to: repository.appending(path: ".gitignore"))
    try git("init -q && git add .gitignore && git -c user.name=t -c user.email=t@t commit -q -m init", in: repository)
    try git("worktree add -q .claude/worktrees/probe -b worktree-probe", in: repository)
    let probe = try #require(try await ClaudeWorktree.list(in: repository).first)
    let notes = probe.path.appending(path: "notes")
    let draft = notes.appending(path: "draft.md")
    let bytes = Data("Unsaved draft\n".utf8)
    try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
    try bytes.write(to: draft)

    await #expect(throws: ClaudeWorktree.Kept.self) { try await probe.removeIfUntouched(from: repository) }
    #expect(try Data(contentsOf: draft) == bytes)
    #expect(try await ClaudeWorktree.list(in: repository).count == 1)
  }
}
