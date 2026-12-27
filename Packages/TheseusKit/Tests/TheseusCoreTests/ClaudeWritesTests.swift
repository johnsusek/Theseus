import Foundation
import Testing
@testable import TheseusCore

@Suite struct ClaudeWritesTests {
  private func save(_ text: String, _ name: String, in folder: URL) throws -> URL {
    let file = folder.appending(path: name)
    try Data(text.utf8).write(to: file)
    return file
  }

  @Test func onlyAnAppletClaudeWroteInFullIsCovered() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ClaudeWritesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    var writes = ClaudeWrites()
    func isCovered() throws -> Bool { writes.cover(try Library.Item.sourceHashes(in: folder), in: folder) }

    writes.note(try save(#"{"name": "Pantry"}"#, "applet.json", in: folder), isWhole: true)
    let main = try save("struct Main {}", "Main.swift", in: folder)
    #expect(try !isCovered())

    // An edit of a file someone else wrote does not make it Claude's.
    writes.note(main, isWhole: false)
    #expect(try !isCovered())

    writes.note(main, isWhole: true)
    #expect(try isCovered())

    _ = try save("struct Main { var edited = 1 }", "Main.swift", in: folder)
    #expect(try !isCovered())
    writes.note(main, isWhole: false)
    #expect(try isCovered())

    _ = try save("struct Other {}", "Other.swift", in: folder)
    #expect(try !isCovered())
  }
}
