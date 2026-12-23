import Foundation
import Testing
@testable import ClaudeWorkspace

/// Edits to a JSON file in a temporary folder, which change only the text of the keys they touch.
struct ClaudeJSONFileTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "json-file-\(UUID().uuidString)").resolvingSymlinksInPath()
  var file: URL { base.appending(path: "settings.json") }

  func write(_ text: String, to url: URL? = nil) throws {
    let url = url ?? file
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func text(_ url: URL? = nil) throws -> String { String(decoding: try Data(contentsOf: url ?? file), as: UTF8.self) }

  func cleanUp() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

  @Test func setsAKeyAndLeavesTheRestByteForByte() async throws {
    defer { cleanUp() }
    try write("{\n  \"zeta\": 0.1,\n  \"alpha\": {\"b\":1,  \"a\":[1,2]},\n  \"enabledPlugins\": {\n    \"lint@market\": true\n  }\n}\n")

    try await ClaudeJSONFile.update(file, [.set(["enabledPlugins", "lint@market"], to: false)])

    #expect(try text() == "{\n  \"zeta\": 0.1,\n  \"alpha\": {\"b\":1,  \"a\":[1,2]},\n  \"enabledPlugins\": {\n    \"lint@market\": false\n  }\n}\n")
  }

  @Test func createsMissingKeysAndObjectsInTheFilesStyle() async throws {
    defer { cleanUp() }
    try write("{\n    \"zeta\": 0.1,\n    \"enabledPlugins\": {}\n}")

    try await ClaudeJSONFile.update(file, [.set(["enabledPlugins", "lint@market"], to: true), .set(["projects", "/a/b", "hasTrustDialogAccepted"], to: true)])

    let expected = """
    {
        "zeta": 0.1,
        "enabledPlugins": {
            "lint@market": true
        },
        "projects": {
            "/a/b": {
                "hasTrustDialogAccepted": true
            }
        }
    }
    """
    #expect(try text() == expected)
  }

  @Test func keepsAnObjectOnOneLineOnOneLine() async throws {
    defer { cleanUp() }
    try write(#"{"a": 1, "b": {"c": true}}"#)

    try await ClaudeJSONFile.update(file, [.set(["b", "d"], to: false), .set(["e", "f"], to: true)])

    #expect(try text() == #"{"a": 1, "b": {"c": true, "d": false}, "e": {"f": true}}"#)
  }

  @Test func deletesKeysWithTheirSeparators() async throws {
    defer { cleanUp() }
    try write("{\n  \"projects\": {\n    \"/a\": {\"x\": [1]},\n    \"/b\": {},\n    \"/c\": 2\n  },\n  \"only\": {\"k\": 1}\n}\n")

    try await ClaudeJSONFile.update(file, [.delete(["projects", "/a"]), .delete(["projects", "/c"]), .delete(["only", "k"]), .delete(["projects", "/missing"]), .delete(["nothing", "here"])])

    #expect(try text() == "{\n  \"projects\": {\n    \"/b\": {}\n  },\n  \"only\": {}\n}\n")
  }

  @Test func addsToAndTakesFromArrays() async throws {
    defer { cleanUp() }
    try write("{\n  \"one\": [\"a\"],\n  \"lines\": [\n    \"a\",\n    \"b\"\n  ],\n  \"empty\": []\n}\n")

    try await ClaudeJSONFile.update(file, [
      .insert("b", into: ["one"]), .insert("c", into: ["lines"]), .insert("a", into: ["lines"]), .insert("x", into: ["empty"]), .insert("y", into: ["new"])
    ])
    #expect(try text() == "{\n  \"one\": [\"a\", \"b\"],\n  \"lines\": [\n    \"a\",\n    \"b\",\n    \"c\"\n  ],\n  \"empty\": [\"x\"],\n  \"new\": [\"y\"]\n}\n")

    try await ClaudeJSONFile.update(file, [.remove("a", from: ["one"]), .remove("c", from: ["lines"]), .remove("a", from: ["lines"]), .remove("x", from: ["empty"]), .remove("z", from: ["missing"])])
    #expect(try text() == "{\n  \"one\": [\"b\"],\n  \"lines\": [\n    \"b\"\n  ],\n  \"empty\": [],\n  \"new\": [\"y\"]\n}\n")
  }

  @Test func removesEveryCopyAndMatchesEscapedStrings() async throws {
    defer { cleanUp() }
    try write(#"{"list": ["a\/b", "c", "a/b"]}"#)

    try await ClaudeJSONFile.update(file, [.remove("a/b", from: ["list"])])

    #expect(try text() == #"{"list": ["c"]}"#)
  }

  @Test func treatsMissingAndBlankFilesAsEmpty() async throws {
    defer { cleanUp() }
    let blank = base.appending(path: "blank.json")
    try write("  \n", to: blank)

    #expect(try ClaudeJSONFile.read(blank).isEmpty)
    #expect(try ClaudeJSONFile.read(file).isEmpty)

    try await ClaudeJSONFile.update(blank, [.set(["a"], to: true)])
    try await ClaudeJSONFile.update(base.appending(path: "new/settings.json"), [.insert("x", into: ["list"])])

    #expect(try text(blank) == "{\n  \"a\": true\n}\n")
    #expect(try text(base.appending(path: "new/settings.json")) == "{\n  \"list\": [\"x\"]\n}\n")
  }

  @Test func refusesMalformedAndNonObjectFilesUntouched() async throws {
    defer { cleanUp() }
    let array = base.appending(path: "array.json")
    try write(#"{"a": "#)
    try write("[1, 2]", to: array)

    await #expect(throws: (any Error).self) { try await ClaudeJSONFile.update(file, [.set(["a"], to: true)]) }
    await #expect(throws: ClaudeJSONFile.Failure.notObject(array)) { try await ClaudeJSONFile.update(array, [.set(["a"], to: true)]) }
    #expect(throws: ClaudeJSONFile.Failure.notObject(array)) { try ClaudeJSONFile.read(array) }
    #expect(try text() == #"{"a": "#)
    #expect(try text(array) == "[1, 2]")
  }

  @Test func refusesAPathThroughAValueOfAnotherType() async throws {
    defer { cleanUp() }
    try write(#"{"projects": [], "list": {}}"#)

    await #expect(throws: ClaudeJSONFile.Failure.mismatch(file, key: "projects")) { try await ClaudeJSONFile.update(file, [.set(["projects", "a"], to: true)]) }
    await #expect(throws: ClaudeJSONFile.Failure.mismatch(file, key: "list")) { try await ClaudeJSONFile.update(file, [.insert("a", into: ["list"])]) }
  }

  @Test func writesThroughASymlinkKeepingPermissions() async throws {
    defer { cleanUp() }
    let target = base.appending(path: "dotfiles/settings.json")
    try write("{}", to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)

    try await ClaudeJSONFile.update(file, [.set(["a"], to: true)])

    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
    #expect(try text(target) == "{\n  \"a\": true\n}")
    #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)
  }

  @Test func runsWritesToOneFileOneAtATime() async throws {
    defer { cleanUp() }
    try write("{}")
    let names = (0..<40).map { "plugin\($0)@market" }

    await withThrowingTaskGroup(of: Void.self) { group in
      for name in names { group.addTask { try await ClaudeJSONFile.update(file, [.set(["enabledPlugins", name], to: true)]) } }
    }

    let plugins = try ClaudeJSONFile.read(file)["enabledPlugins"] as? [String: Bool]
    #expect(plugins?.keys.sorted() == names.sorted())
  }

  @Test func waitsForALockTheOtherProcessReleases() async throws {
    defer { cleanUp() }
    try write("{}")
    let lock = URL(filePath: file.path + ".lock")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)

    Task {
      try await Task.sleep(for: .milliseconds(250))
      try FileManager.default.removeItem(at: lock)
    }
    try await ClaudeJSONFile.update(file, locked: true, [.set(["a"], to: true)])

    #expect(try ClaudeJSONFile.read(file)["a"] as? Bool == true)
    #expect(!FileManager.default.fileExists(atPath: lock.path))
  }
}
