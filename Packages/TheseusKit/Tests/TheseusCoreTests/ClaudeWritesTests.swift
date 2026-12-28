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

    let manifest = try save(#"{"name": "Pantry"}"#, "applet.json", in: folder)
    writes.note(manifest, original: nil, result: try Data(contentsOf: manifest))
    let main = try save("struct Main {}", "Main.swift", in: folder)
    #expect(try !isCovered())

    writes.note(main, original: Data("unverified".utf8), result: try Data(contentsOf: main))
    #expect(try !isCovered())

    let original = try Data(contentsOf: main)
    writes.note(main, original: nil, result: original)
    #expect(try isCovered())

    _ = try save("struct Main { var edited = 1 }", "Main.swift", in: folder)
    #expect(try !isCovered())
    let edited = try Data(contentsOf: main)
    var stale = writes
    stale.note(main, original: Data("outside".utf8), result: edited)
    #expect(try !stale.cover(Library.Item.sourceHashes(in: folder), in: folder))
    writes.note(main, original: original, result: edited)
    #expect(try isCovered())

    _ = try save("struct Other {}", "Other.swift", in: folder)
    #expect(try !isCovered())
  }
}
