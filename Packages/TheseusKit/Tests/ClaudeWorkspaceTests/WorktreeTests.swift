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

    try await probe.remove(from: repository, deletingBranch: true)
    #expect(try await ClaudeWorktree.list(in: repository).isEmpty)
    await #expect(throws: EngineError.self) { try await probe.remove(from: repository, deletingBranch: false) }
  }
}
