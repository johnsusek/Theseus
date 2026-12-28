@testable import ConversationKit
import Foundation
import Testing

/// Which files a transcript link may open in their default app.
@MainActor
struct ConversationLinksTests {
  @Test(arguments: [("build.command", 0o644, true), ("Setup.SH", 0o644, true), ("tool", 0o755, true), ("notes.md", 0o644, false), ("script.py", 0o644, false)])
  func runnableFiles(name: String, permissions: Int, canRun: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: folder) } catch { Issue.record(error) }
    }

    let file = folder.appending(path: name)
    try Data().write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)

    #expect(ConversationLinks.canRun(file) == canRun)
  }
}
