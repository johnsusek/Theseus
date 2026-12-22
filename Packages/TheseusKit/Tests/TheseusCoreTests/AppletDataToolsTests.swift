import ClaudeEngine
import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletDataToolsTests {
  @Test func argumentsNeedACollectionNameAndAScript() throws {
    #expect(try AppletDataTools.arguments(["collection": "items", "script": "return records.length"]) == AppletDataTools.Arguments(collection: "items", script: "return records.length"))

    for input: JSONValue in [
      ["script": "return 1"],
      ["collection": "Items", "script": "return 1"],
      ["collection": "../items", "script": "return 1"],
      ["collection": "attachments", "script": "return 1"],
      ["collection": "items"],
      ["collection": "items", "script": "  \n"],
      ["collection": "items", "script": .string(String(repeating: "x", count: AppletDataTools.scriptLimit + 1))]
    ] {
      #expect(throws: ToolFailure.self) { try AppletDataTools.arguments(input) }
    }
  }

  @Test func readSetsIdsFromFileNamesAndSkipsWhatIsNoObject() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "data-tools-\(UUID().uuidString)", directoryHint: .isDirectory)
    let items = folder.appending(path: "data/items", directoryHint: .isDirectory)
    defer {
      do { try FileManager.default.removeItem(at: folder) } catch { Issue.record(error) }
    }

    try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
    try Data(#"{"id": "wrong", "name": "Lamp"}"#.utf8).write(to: items.appending(path: "b.json"))
    try Data(#"{"name": "Chair"}"#.utf8).write(to: items.appending(path: "a.json"))
    try Data("[1, 2]".utf8).write(to: items.appending(path: "c.json"))
    try Data("{}".utf8).write(to: items.appending(path: "Upper.json"))
    try Data("notes".utf8).write(to: items.appending(path: "notes.txt"))

    let read = try AppletDataTools.read("items", in: folder)

    #expect(read.records == [["id": "a", "name": "Chair"], ["id": "b", "name": "Lamp"]])
    #expect(read.unreadable == ["items/c.json"])
    #expect(Set(read.files.keys) == ["items/a.json", "items/b.json"])
    #expect(throws: ToolFailure.self) { try AppletDataTools.read("rooms", in: folder) }
  }

  @Test func aBatchWritesChangesAndRemovalsOverWhatWasRead() throws {
    let collection = AppletDataTools.Collection(records: [], files: ["items/a.json": Data("{}".utf8), "items/b.json": Data("{}".utf8)])
    let update = DataScript.Update(changed: [["id": "a", "path": "attachments/x.heic"]], deleted: ["b"], unchanged: 3)
    let batch = try AppletDataTools.batch(update, in: collection, named: "items")

    #expect(batch.changes.count == 2)
    #expect(batch.changes["items/b.json"] == .some(nil))
    #expect(String(decoding: try #require(batch.changes["items/a.json"] ?? nil), as: UTF8.self) == "{\n  \"id\" : \"a\",\n  \"path\" : \"attachments/x.heic\"\n}")
    #expect(batch.expected["items/a.json"] == .some(Data("{}".utf8)))
    #expect(batch.expected["items/b.json"] == .some(Data("{}".utf8)))
  }

  @Test func aRecordOverTheLimitRefusesTheBatch() {
    let update = DataScript.Update(changed: [["id": "a", "text": .string(String(repeating: "x", count: 300))]])

    #expect(throws: ToolFailure.self) { try AppletDataTools.batch(update, in: AppletDataTools.Collection(), named: "items", limits: ArtifactDataLimits(record: 200)) }
  }
}
