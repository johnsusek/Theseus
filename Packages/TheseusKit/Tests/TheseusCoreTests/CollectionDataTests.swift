import Foundation
import Testing
@testable import TheseusCore

@Suite struct CollectionDataTests {
  private func folder(_ files: [String: String] = [:]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "CollectionDataTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for (path, text) in files {
      let file = folder.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }

    return folder
  }

  @Test func recordNamesAreOneFolderDownInLowercase() {
    let folder = URL(filePath: "/tmp/applet", directoryHint: .isDirectory)

    for name in ["items/0j3k8q2a7m.json", "items/sample-1.json", "room_list/a_b.json"] {
      #expect(ArtifactRoutes.dataFile(name, in: folder) == folder.appending(path: "data/\(name)"), "\(name)")
    }

    for name in ["Items/a.json", "items/A.json", "items/a.md", "items/deep/a.json", "/items/a.json", "items/.json", "items/../a.json", "attachments/a.json", "items/a b.json", "../items/a.json", String(repeating: "a", count: 65) + "/a.json", "items/" + String(repeating: "a", count: 65) + ".json"] {
      #expect(ArtifactRoutes.dataFile(name, in: folder) == nil, "\(name)")
    }

    #expect(ArtifactRoutes.record("items/x-1.json")! == ("items", "x-1"))
    #expect(ArtifactRoutes.record("notes.json") == nil)
  }

  @Test func listingReadsRecordsBesideDataFilesInDataOnly() throws {
    let folder = try folder(["data/notes.json": "{}", "data/items/a.json": #"{"name":"A"}"#, "data/items/b.json": "{}", "data/items/Bad.json": "{}", "data/items/c.txt": "", "data/items/deep/d.json": "{}", "data/attachments/e.json": "{}", "tags/t.json": "{}", "top.json": "{}", "Views/f.json": "{}", "Main.swift": ""])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    #expect(ArtifactRoutes.dataFiles(in: folder).files.keys.sorted() == ["items/a.json", "items/b.json", "notes.json"])
  }

  @Test func aLinkInACollectionsPlaceIsNeitherReadNorWrittenThrough() throws {
    let folder = try folder(["data/notes.json": "{}"])
    let outside = try self.folder(["a.json": "{}"])
    defer { for directory in [folder, outside] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } } }

    try FileManager.default.createSymbolicLink(at: folder.appending(path: "data/items"), withDestinationURL: outside)

    #expect(ArtifactRoutes.dataFiles(in: folder).files.keys.sorted() == ["notes.json"])
    #expect(throws: (any Error).self) { try ArtifactRoutes.readData("items/a.json", in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.writeData("items/b.json", Data("{}".utf8), in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.saveData("items/a.json", nil, replacing: Data("{}".utf8), in: folder) }
    #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "b.json").path))
    #expect(FileManager.default.fileExists(atPath: outside.appending(path: "a.json").path))
  }

  @Test func savingARecordMakesItsFoldersAndRemovingDeletesItsFile() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let record = Data(#"{"name":"A"}"#.utf8)

    try ArtifactRoutes.saveData("items/a.json", record, replacing: nil, in: folder)
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "data/items/a.json").path))
    #expect(try ArtifactRoutes.readData("items/a.json", in: folder) == record)
    #expect(throws: ToolFailure.self) { try ArtifactRoutes.saveData("items/a.json", nil, replacing: Data("{}".utf8), in: folder) }

    try ArtifactRoutes.saveData("items/a.json", nil, replacing: record, in: folder)
    #expect(try ArtifactRoutes.readData("items/a.json", in: folder) == nil)
    #expect(ArtifactRoutes.dataFiles(in: folder).files.isEmpty)
  }

  @Test func readingNamesRereadsOnlyThoseFilesAndCollections() throws {
    let folder = try folder(["data/notes.json": "[1]", "data/items/a.json": "{}", "data/items/b.json": "{}", "data/tags/t.json": "{}"])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let data = folder.appending(path: "data", directoryHint: .isDirectory)
    let before = ArtifactRoutes.dataFiles(in: folder)

    try Data("[2]".utf8).write(to: data.appending(path: "notes.json"))
    try Data(#"{"a":1}"#.utf8).write(to: data.appending(path: "items/a.json"))
    try FileManager.default.removeItem(at: data.appending(path: "items/b.json"))
    try FileManager.default.removeItem(at: data.appending(path: "tags"))

    let one = before.reading(["items/a.json"], in: folder)
    #expect(one.changedNames(from: before) == ["items/a.json"])

    let gone = before.reading(["items/b.json", "tags"], in: folder)
    #expect(gone.changedNames(from: before) == ["items/b.json", "tags/t.json"])
    #expect(gone.files["items/a.json"] == Data("{}".utf8))

    let collection = before.reading(["items"], in: folder)
    #expect(collection.changedNames(from: before) == ["items/a.json", "items/b.json"])
    #expect(before.reading(["Main.swift", "Views/Row.swift", "attachments"], in: folder) == before)
  }

  @Test func aRecordThatFailsToReadKeepsItsLastBytes() throws {
    let folder = try folder(["data/items/a.json": "{}"])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let before = ArtifactRoutes.dataFiles(in: folder)
    try Data("{".utf8).write(to: folder.appending(path: "data/items/a.json"))

    let after = before.reading(["items/a.json"], in: folder)
    #expect(after.files["items/a.json"] == Data("{}".utf8))
    #expect(after.failures["items/a.json"] != nil)
    #expect(after.changedNames(from: before) == ["items/a.json"])
  }

  @Test func recordsCountTowardTheFolderCapOfAnArtifact() throws {
    let body = "\"\(String(repeating: "a", count: 999_998))\""
    let folder = try folder(Dictionary(uniqueKeysWithValues: (10...21).map { ("data/items/r\($0).json", body) }))
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let snapshot = ArtifactRoutes.dataFiles(in: folder)
    let names = (10...21).map { "items/r\($0).json" }

    #expect(snapshot.files.keys.sorted() == Array(names.prefix(10)))
    #expect(snapshot.failures == Dictionary(uniqueKeysWithValues: names.dropFirst(10).map { ($0, ArtifactRoutes.folderLimitFailure) }))

    let reread = snapshot.reading(["items/r21.json"], in: folder)
    #expect(reread.files["items/r21.json"] == nil)
    #expect(reread.failures["items/r21.json"] == ArtifactRoutes.folderLimitFailure)
  }

  @Test func limitsDifferForDockAppletsAndOtherApplets() throws {
    let big = Data(count: 300 << 10)
    let library = Library.appletLibrary.appending(path: "inventory/applet", directoryHint: .isDirectory)

    #expect(ArtifactDataLimits.of(library) == .appletLibrary)
    #expect(ArtifactDataLimits.of(URL(filePath: "/tmp/project/pantry", directoryHint: .isDirectory)) == .artifact)

    #expect(throws: ToolFailure.self) { try ArtifactDataLimits.appletLibrary.check("items/a.json", big, among: [:]) }
    try ArtifactDataLimits.appletLibrary.check("notes.json", big, among: [:])
    try ArtifactDataLimits.artifact.check("items/a.json", big, among: [:])

    let full = Dictionary(uniqueKeysWithValues: (0..<40).map { ("items/\($0).json", Data(count: 256 << 10)) })
    try ArtifactDataLimits.appletLibrary.check("items/new.json", Data(count: 10), among: full)
    #expect(throws: ToolFailure.self) { try ArtifactDataLimits.artifact.check("items/new.json", Data(count: 10), among: full) }

    var small = ArtifactDataLimits.appletLibrary
    small.records = 2
    let two = ["items/a.json": Data(), "items/b.json": Data(), "tags/a.json": Data()]
    #expect(throws: ToolFailure.self) { try small.check("items/c.json", Data(), among: two) }
    try small.check("items/a.json", Data("{}".utf8), among: two)
    try small.check("tags/b.json", Data(), among: two)
  }
}
