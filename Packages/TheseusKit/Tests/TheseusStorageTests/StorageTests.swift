import Foundation
import Testing
import TheseusStorage

struct StorageTests {
  struct Note: Codable, Equatable {
    var title: String
    var at: Date
  }

  private let folder = FileManager.default.temporaryDirectory.appending(path: "StorageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  private let note = Note(title: "Pantry", at: Date(timeIntervalSince1970: 1_800_000_000))

  private func removeFolder() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

  @Test func appPathsNameTheSupportAndCachesFolders() {
    #expect(AppPaths.support.path == URL.applicationSupportDirectory.appending(path: "Theseus").path)
    #expect(AppPaths.caches.path == URL.cachesDirectory.appending(path: "net.johnsolo.Theseus").path)
  }

  /// The agent's helper app has a bundle identifier of its own, so it names Theseus's folder rather than its own, and keeps its stores
  /// apart from Theseus's in it.
  @Test func theAgentsStoresAreInTheirOwnSupportFolder() {
    #expect(AppPaths.agent.path == URL.applicationSupportDirectory.appending(path: "Theseus/Agent").path)
    #expect(AppPaths.agent.hasDirectoryPath)
  }

  @Test(arguments: [StoreFile<Note>.Format.json, .jsonISO8601, .compactJSON, .binaryPropertyList])
  func aWrittenValueReadsBackInEachFormat(format: StoreFile<Note>.Format) throws {
    defer { removeFolder() }

    let file = StoreFile<Note>(folder.appending(path: "nested/note"), format: format)
    #expect(try file.read() == nil)

    try file.write(note)
    #expect(try file.read() == note)
  }

  @Test func jsonIsSortedAndPrettyWithTheChosenDates() throws {
    defer { removeFolder() }

    let plain = StoreFile<Note>(folder.appending(path: "plain.json"))
    let dated = StoreFile<Note>(folder.appending(path: "dated.json"), format: .jsonISO8601)
    try plain.write(note)
    try dated.write(note)

    #expect(try String(contentsOf: plain.url, encoding: .utf8) == "{\n  \"at\" : 821692800,\n  \"title\" : \"Pantry\"\n}")
    #expect(try String(contentsOf: dated.url, encoding: .utf8) == "{\n  \"at\" : \"2027-01-15T08:00:00Z\",\n  \"title\" : \"Pantry\"\n}")
  }

  @Test func compactJSONIsWhatAPlainEncoderWrites() throws {
    defer { removeFolder() }

    let single = StoreFile<[String: [Date]]>(folder.appending(path: "single.json"), format: .compactJSON)
    try single.write(["at": [note.at]])
    let written = try Data(contentsOf: single.url)
    #expect(String(decoding: written, as: UTF8.self) == "{\"at\":[821692800]}")
    #expect(written == (try JSONEncoder().encode(["at": [note.at]])))
    #expect(!written.contains(UInt8(ascii: "\n")))
    #expect(!written.contains(UInt8(ascii: " ")))

    let keyed = StoreFile<[String: Note]>(folder.appending(path: "keyed.json"), format: .compactJSON)
    let notes = ["b": note, "a": note, "c": note]
    try keyed.write(notes)
    #expect(try keyed.read() == notes)
  }

  @Test func aFailedSaveLeavesTheValueAndThrows() throws {
    defer { removeFolder() }

    let file = StoreFile<[String]>(folder.appending(path: "list.json"))
    var stored = StoredValue(file, default: ["kept"])
    try FileManager.default.createDirectory(at: file.url.appending(path: "blocker"), withIntermediateDirectories: true)

    #expect(throws: (any Error).self) { try stored.save(["lost"]) }
    #expect(stored.value == ["kept"])
    #expect(stored.readError == nil)
  }

  @Test func anUnreadableFileThrows() throws {
    defer { removeFolder() }

    let file = StoreFile<Note>(folder.appending(path: "note.json"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{".utf8).write(to: file.url)

    #expect(throws: DecodingError.self) { try file.read() }
  }

  @Test func aStoredValueStartsAtItsDefaultAndKeepsOnlySavedChanges() throws {
    defer { removeFolder() }

    let file = StoreFile<[String]>(folder.appending(path: "list.json"))
    var stored = StoredValue(file, default: ["first"])
    #expect(stored.value == ["first"])
    #expect(stored.readError == nil)

    try stored.save(["first", "second"])
    #expect(stored.value == ["first", "second"])

    stored.value.append("third")
    try stored.save()
    #expect(StoredValue(file, default: []).value == ["first", "second", "third"])
  }

  @Test func aStoredValueLeavesAnUnreadableFileAloneUntilItReads() throws {
    defer { removeFolder() }

    let file = StoreFile<[String]>(folder.appending(path: "list.json"))
    try file.write(["kept"])
    let damaged = Data("[\"kept\"".utf8)
    try damaged.write(to: file.url)

    var stored = StoredValue(file, default: [])
    #expect(stored.readError != nil)
    #expect(stored.value == [])
    #expect(throws: (any Error).self) { try stored.save(["lost"]) }
    stored.value = ["lost"]
    #expect(throws: (any Error).self) { try stored.save() }
    #expect(stored.value == ["lost"])
    #expect(try Data(contentsOf: file.url) == damaged)

    try file.write(["kept"])
    stored.reload()
    #expect(stored.readError == nil)
    #expect(stored.value == ["kept"])
    try stored.save(["kept", "added"])
    #expect(try file.read() == ["kept", "added"])
  }

  @Test func aFailedReloadKeepsTheValueInMemory() throws {
    defer { removeFolder() }

    let file = StoreFile<[String]>(folder.appending(path: "list.json"))
    try file.write(["read"])
    var stored = StoredValue(file, default: [])
    try Data("not json".utf8).write(to: file.url)

    stored.reload()
    #expect(stored.readError != nil)
    #expect(stored.value == ["read"])
  }
}
