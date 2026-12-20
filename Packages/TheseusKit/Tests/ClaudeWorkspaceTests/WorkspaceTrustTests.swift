import Foundation
import Testing
@testable import ClaudeWorkspace

struct WorkspaceTrustTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "trust-\(UUID().uuidString)").resolvingSymlinksInPath()
  var config: URL { base.appending(path: ".claude.json") }

  func makeFolder(_ path: String) throws -> URL {
    let folder = base.appending(path: path, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func missingConfigTrustsNothing() throws {
    let folder = try makeFolder("plain")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    #expect(try !WorkspaceTrust.isTrusted(folder, config: config))
  }

  @Test func trustsTheRepositoryRootAndKeepsTheRest() async throws {
    let repository = try makeFolder("repo")
    let inner = try makeFolder("repo/Sources/App")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }
    try FileManager.default.createDirectory(at: repository.appending(path: ".git"), withIntermediateDirectories: true)
    try Data(#"{"numStartups": 3, "projects": {"/elsewhere": {"allowedTools": []}}}"#.utf8).write(to: config)

    try await WorkspaceTrust.trust(inner, config: config)

    #expect(try WorkspaceTrust.isTrusted(inner, config: config))
    #expect(try WorkspaceTrust.isTrusted(repository, config: config))
    let contents = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
    let projects = try #require(contents["projects"] as? [String: Any])
    #expect(contents["numStartups"] as? Int == 3)
    #expect(projects["/elsewhere"] != nil)
    #expect((projects[repository.standardizedFileURL.path] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true)
  }

  @Test func worktreeSharesItsRepositorysTrust() async throws {
    let repository = try makeFolder("repo")
    let worktree = try makeFolder("repo/.claude/worktrees/x")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }
    try FileManager.default.createDirectory(at: repository.appending(path: ".git/worktrees/x"), withIntermediateDirectories: true)
    try Data("gitdir: \(repository.path)/.git/worktrees/x\n".utf8).write(to: worktree.appending(path: ".git"))

    #expect(WorkspaceTrust.trustRoot(of: worktree).path == repository.standardizedFileURL.path)
    try await WorkspaceTrust.trust(worktree, config: config)

    #expect(try WorkspaceTrust.isTrusted(worktree, config: config))
    let contents = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
    #expect((contents["projects"] as? [String: Any])?.keys.sorted() == [repository.standardizedFileURL.path])
  }

  @Test func writesThroughASymlinkedConfigAndReleasesTheLock() async throws {
    let folder = try makeFolder("plain")
    let target = base.appending(path: "dotfiles.json")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }
    try Data("{}".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: config, withDestinationURL: target)

    try await WorkspaceTrust.trust(folder, config: config)

    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: config.path) == target.path)
    #expect(try WorkspaceTrust.isTrusted(folder, config: config))
    #expect(!FileManager.default.fileExists(atPath: config.path + ".lock"))
  }

  @Test func stopsAtTheRepositoryRoot() async throws {
    let repository = try makeFolder("repo")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }
    try FileManager.default.createDirectory(at: repository.appending(path: ".git"), withIntermediateDirectories: true)
    try await WorkspaceTrust.trust(base, config: config)

    #expect(try WorkspaceTrust.isTrusted(try makeFolder("loose"), config: config))
    #expect(try !WorkspaceTrust.isTrusted(repository, config: config))
  }

  @Test func unreadableConfigThrows() throws {
    let folder = try makeFolder("plain")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }
    try Data("{".utf8).write(to: config)

    #expect(throws: (any Error).self) { try WorkspaceTrust.isTrusted(folder, config: config) }
  }
}
