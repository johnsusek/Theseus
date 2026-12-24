import Foundation
import Testing
@testable import AppletConversations

/// A file link in an applet's panel opens in its default app only when that shows the file; anything that runs is revealed in Finder.
struct FileLinkTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "FileLinkTests-\(UUID().uuidString)", directoryHint: .isDirectory)

  private func file(_ name: String) throws -> URL {
    let url = folder.appending(path: name)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("text".utf8).write(to: url)
    return url
  }

  @Test func documentsOpenAndProgramsAreRevealed() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    #expect(AppletPanelController.opensInDefaultApp(try file("notes.md")))
    #expect(AppletPanelController.opensInDefaultApp(try file("data.json")))
    #expect(AppletPanelController.opensInDefaultApp(try file("photo.png")))
    #expect(!AppletPanelController.opensInDefaultApp(try file("run.sh")))
    #expect(!AppletPanelController.opensInDefaultApp(try file("run.command")))
    #expect(!AppletPanelController.opensInDefaultApp(try file("tool.py")))
    #expect(!AppletPanelController.opensInDefaultApp(folder))
    #expect(!AppletPanelController.opensInDefaultApp(folder.appending(path: "missing.txt")))
  }
}
