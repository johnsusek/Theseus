import Foundation
import Testing
import ClaudeWorkspace

struct GitTests {
  @Test func runsInTheDirectoryAndReturnsNilOnFailure() async throws {
    let repository = FileManager.default.temporaryDirectory.appending(path: "git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: repository) } }

    #expect(try await git(["rev-parse", "--show-toplevel"], in: repository, limit: 1 << 16) == nil)
    #expect(try await git(["init", "-q"], in: repository, limit: 1 << 16) == "")
    #expect(try await git(["rev-parse", "--show-toplevel"], in: repository, limit: 1 << 16)?.hasSuffix("/\(repository.lastPathComponent)\n") == true)
    #expect(try await git(["show", "HEAD:./missing"], in: repository, limit: 1 << 16) == nil)
  }
}
