import CoreServices
import Foundation
import Testing
@testable import TheseusCore

@MainActor
@Suite struct LocalArtifactTests {
  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "LocalArtifactTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: ".hidden"), withIntermediateDirectories: true)
    try Data("<title>Page</title>".utf8).write(to: folder.appending(path: "index.html"))
    try Data("{\"a\":1}".utf8).write(to: folder.appending(path: "notes.json"))
    try Data("secret".utf8).write(to: folder.appending(path: ".hidden/key"))
    return folder
  }

  private func reply(_ method: String, _ path: String, body: String = "", in folder: URL) -> ArtifactReply {
    ArtifactRoutes.reply(method: method, path: path, body: Data(body.utf8), folder: folder)
  }

  private func status(_ reply: ArtifactReply) -> Int? {
    if case .asset = reply { return 200 }
    guard case .response(let status, _, _) = reply else { return nil }
    return status
  }

  @Test func manifestSymbolAndTintRoundTrip() throws {
    let manifest = LocalArtifact.Manifest(name: "Pantry", symbol: "carrot.fill", tint: "orange")
    let decoded = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: JSONEncoder().encode(manifest))
    let plain = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name":"Pantry"}"#.utf8))
    let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(LocalArtifact.Manifest(name: "Pantry"))) as? [String: String])

    #expect(decoded == manifest)
    #expect(decoded.hasIcon)
    #expect(plain.symbol == nil && plain.tint == nil && !plain.hasIcon)
    #expect(json == ["name": "Pantry"])
  }

  @Test func anUnknownTintStillDecodes() throws {
    let manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name":"A","symbol":"star","tint":"chartreuse"}"#.utf8))

    #expect(manifest.tint == "chartreuse")
    #expect(AppTint(rawValue: "chartreuse") == nil)
    #expect(AppTint(rawValue: "indigo") == .indigo)
  }

  @Test func servesFilesAndIndex() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    guard case .asset(let type, let size, let handle?) = reply("GET", "/", in: folder) else { Issue.record("no page"); return }

    #expect(type == "text/html; charset=utf-8")
    #expect(try handle.readToEnd() == Data("<title>Page</title>".utf8))
    #expect(size == 19)
    #expect(reply("HEAD", "/", in: folder) == .asset(type: type, size: size, handle: nil))
    #expect(status(reply("GET", "/missing.css", in: folder)) == 404)
    #expect(status(reply("GET", "/.hidden/key", in: folder)) == 404)
    #expect(status(reply("GET", "/../etc/passwd", in: folder)) == 404)
    #expect(status(reply("POST", "/index.html", in: folder)) == 405)
  }

  @Test func readsAndWritesData() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    #expect(status(reply("PUT", "/_data/notes.json", body: "{\"a\":", in: folder)) == 400)
    #expect(status(reply("PUT", "/_data/notes.json", body: "{\"a\":2}", in: folder)) == 204)
    #expect(try String(contentsOf: folder.appending(path: "notes.json"), encoding: .utf8) == "{\"a\":2}")

    guard case .response(200, "application/json", let body) = reply("GET", "/_data/notes.json", in: folder) else { Issue.record("no data"); return }

    #expect(String(decoding: body, as: UTF8.self) == "{\"a\":2}")
    #expect(status(reply("GET", "/_data/other.json", in: folder)) == 404)
    #expect(status(reply("PUT", "/_data/../x.json", body: "{}", in: folder)) == 404)
    #expect(status(reply("PUT", "/_data/index.html", body: "{}", in: folder)) == 404)
    #expect(reply("GET", "/_data/events", in: folder) == .events)
    #expect(status(reply("PUT", "/_data/events", in: folder)) == 405)
  }

  @Test func assetLinksStayInsideTheArtifactFolder() throws {
    let folder = try folder()
    let sibling = URL(filePath: folder.path + "-sibling", directoryHint: .isDirectory)
    let manager = FileManager.default
    try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
    defer { for directory in [folder, sibling] { #expect(throws: Never.self) { try manager.removeItem(at: directory) } } }

    try Data("sibling".utf8).write(to: sibling.appending(path: "index.html"))
    try manager.createSymbolicLink(at: folder.appending(path: "inside.html"), withDestinationURL: folder.appending(path: "index.html"))
    try manager.createSymbolicLink(at: folder.appending(path: "sibling"), withDestinationURL: sibling)

    #expect(status(reply("GET", "/inside.html", in: folder)) == 200)
    #expect(status(reply("GET", "/sibling/index.html", in: folder)) == 404)
    #expect(status(reply("HEAD", "/sibling/", in: folder)) == 404)
  }

  @Test func dataRoutesRequireARegularJSONFile() throws {
    let folder = try folder()
    let manager = FileManager.default
    defer { #expect(throws: Never.self) { try manager.removeItem(at: folder) } }

    let notes = folder.appending(path: "notes.json")
    try manager.createSymbolicLink(at: folder.appending(path: "alias.json"), withDestinationURL: notes)

    #expect(status(reply("GET", "/_data/alias.json", in: folder)) == 404)
    #expect(status(reply("PUT", "/_data/alias.json", body: "[]", in: folder)) == 403)
    #expect(try String(contentsOf: notes, encoding: .utf8) == "{\"a\":1}")
    #expect(status(reply("PUT", "/_data/new.json", body: "[]", in: folder)) == 204)
  }

  @Test func aSwiftFolderWithoutAPageIsNative() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    #expect(!LocalArtifact.isNative(folder))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    #expect(!LocalArtifact.isNative(folder))
    try FileManager.default.removeItem(at: folder.appending(path: "index.html"))
    #expect(LocalArtifact.isNative(folder))
    #expect(try LocalArtifact.adopt(folder).isNative)
  }

  @Test func nativeDataFilesAreTopLevelJSON() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try Data("{}".utf8).write(to: folder.appending(path: "bad name.json"))
    try ArtifactRoutes.writeData("todo-list.json", Data("[1]".utf8), in: folder)
    #expect(throws: (any Error).self) { try ArtifactRoutes.writeData("todo.json", Data("[1".utf8), in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.writeData("../todo.json", Data("[1]".utf8), in: folder) }
    #expect(ArtifactRoutes.dataFiles(in: folder).files == ["notes.json": Data("{\"a\":1}".utf8), "todo-list.json": Data("[1]".utf8)])
  }

  @Test func theManifestIsReservedAcrossDataRoutes() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let manifest = Data(#"{"name":"Fixture"}"#.utf8)
    let file = LocalArtifact.manifestFile(in: folder)
    try manifest.write(to: file)

    for name in ["artifact.json", "ARTIFACT.json"] {
      #expect(ArtifactRoutes.dataFile(name, in: folder) == nil)
      #expect(throws: ToolFailure.self) { try ArtifactRoutes.readData(name, in: folder) }
      #expect(throws: ToolFailure.self) { try ArtifactRoutes.saveData(name, Data("{}".utf8), replacing: manifest, in: folder) }
      #expect(status(reply("GET", "/_data/\(name)", in: folder)) == 404)
      #expect(status(reply("PUT", "/_data/\(name)", body: "{}", in: folder)) == 404)
    }

    #expect(ArtifactRoutes.dataFiles(in: folder).files.keys.sorted() == ["notes.json"])
    #expect(try Data(contentsOf: file) == manifest)
  }

  @Test func unreadableNativeDataSurvivesAnEdit() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let file = folder.appending(path: "notes.json")
    let original = Data("[1]".utf8)
    let edit = Data("[1,2]".utf8)
    try original.write(to: file)

    let readable = ArtifactRoutes.dataFiles(in: folder)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

    let first = ArtifactRoutes.dataFiles(in: folder)
    let refresh = ArtifactRoutes.dataFiles(in: folder, keeping: readable)
    #expect(first.files["notes.json"] == nil)
    #expect(first.failures["notes.json"] != nil)
    #expect(refresh.files["notes.json"] == original)
    #expect(refresh.failures["notes.json"] != nil)
    #expect(throws: (any Error).self) { try ArtifactRoutes.saveData("notes.json", edit, replacing: nil, in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.saveData("notes.json", edit, replacing: original, in: folder) }

    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(try Data(contentsOf: file) == original)
    #expect(ArtifactRoutes.dataFiles(in: folder, keeping: refresh).failures.isEmpty)
    try ArtifactRoutes.saveData("notes.json", edit, replacing: original, in: folder)
    #expect(ArtifactRoutes.dataFiles(in: folder).files["notes.json"] == edit)
  }

  @Test func aBatchWritesNothingWhenAnyFileChanged() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let first = Data("[1]".utf8)
    let second = Data("[2]".utf8)
    let changed = Data("[9]".utf8)
    try ArtifactRoutes.writeData("a.json", first, in: folder)
    try ArtifactRoutes.writeData("b.json", changed, in: folder)

    #expect(throws: ToolFailure.self) {
      try ArtifactRoutes.saveBatch(["a.json": Data("[3]".utf8), "b.json": Data("[4]".utf8), "c.json": Data("[5]".utf8)], replacing: ["a.json": first, "b.json": second, "c.json": nil], in: folder)
    }
    let files = ArtifactRoutes.dataFiles(in: folder).files
    #expect(files["a.json"] == first && files["b.json"] == changed && files["c.json"] == nil)
  }

  @Test func aDataNameInAnotherCaseIsAnAliasOnlyWhenItIsTheSameFile() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let caseSensitive = try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true

    #expect(ArtifactRoutes.aliases(of: "Notes.json", among: ["notes.json", "other.json"], in: folder) == (caseSensitive ? [] : ["notes.json"]))
    #expect(ArtifactRoutes.aliases(of: "missing.json", among: ["Missing.json"], in: folder).isEmpty)
  }

  @Test func aBatchCreatesAndRemovesFiles() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let first = Data("[1]".utf8)
    let created = Data("[2]".utf8)
    try ArtifactRoutes.writeData("a.json", first, in: folder)

    try ArtifactRoutes.saveBatch(["a.json": nil, "c.json": created], replacing: ["a.json": first, "c.json": nil], in: folder)
    var files = ArtifactRoutes.dataFiles(in: folder).files
    #expect(files["a.json"] == nil && files["c.json"] == created)

    try ArtifactRoutes.saveBatch(["a.json": first, "c.json": nil], replacing: ["a.json": nil, "c.json": created], in: folder)
    files = ArtifactRoutes.dataFiles(in: folder).files
    #expect(files["a.json"] == first && files["c.json"] == nil)
  }

  @Test func aNativeSaveCanRetryAfterWritePermissionReturns() throws {
    let folder = try folder()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
      #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
    }

    let original = Data("[1]".utf8)
    let edit = Data("[2]".utf8)
    try ArtifactRoutes.writeData("notes.json", original, in: folder)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    #expect(throws: (any Error).self) { try ArtifactRoutes.saveData("notes.json", edit, replacing: original, in: folder) }
    #expect(ArtifactRoutes.dataFiles(in: folder).files["notes.json"] == original)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try ArtifactRoutes.saveData("notes.json", edit, replacing: original, in: folder)
    #expect(ArtifactRoutes.dataFiles(in: folder).files["notes.json"] == edit)
    #expect(throws: ToolFailure.self) { try ArtifactRoutes.saveData("notes.json", Data("[3]".utf8), replacing: original, in: folder) }
  }

  @Test func adoptWritesAManifestOnce() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let artifact = try LocalArtifact.adopt(folder)
    #expect(artifact.manifest.name == folder.lastPathComponent)
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "artifact.json").path))
    #expect(try LocalArtifact.adopt(folder) == artifact)
  }

  @Test func addressesAreStablePerFolder() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let artifact = try LocalArtifact.adopt(folder)
    #expect(artifact.url.absoluteString == "artifact://\(artifact.id)/")
    #expect(artifact.id == LocalArtifact.id(for: URL(filePath: folder.path + "/")))
    #expect(artifact.id != LocalArtifact.id(for: folder.appending(path: "other")))
  }

  @Test func discoveryIgnoresUnrelatedChanges() {
    let fileEdit = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)
    let directoryMove = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemRenamed)

    #expect(affectsArtifactDiscovery("artifact.json", flags: fileEdit))
    #expect(affectsArtifactDiscovery("a/b/c/artifact.json", flags: fileEdit))
    #expect(affectsArtifactDiscovery("a/b/c", flags: directoryMove))
    #expect(affectsArtifactDiscovery("a/b/c/d/artifact.json", flags: fileEdit))
    #expect(affectsArtifactDiscovery("a/b/c/d", flags: directoryMove))
    #expect(!affectsArtifactDiscovery(".claude/triggers/report.md", flags: fileEdit))
    #expect(!affectsArtifactDiscovery("node_modules/a", flags: directoryMove))
    #expect(!affectsArtifactDiscovery("a/index.html", flags: fileEdit))
  }

  @Test func findsManifestsBelowRootsButNotInHiddenOrDependencyFolders() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "FindArtifacts-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    for (path, name) in [("", "Root"), ("a/b", "Nested"), ("node_modules/x", "Dependency"), (".hidden", "Hidden"), ("a/b/c/d", "Deep")] {
      let folder = root.appending(path: path, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("{\"name\":\"\(name)\"}".utf8).write(to: folder.appending(path: "artifact.json"))
    }

    let found = await ArtifactDiscovery(project: root).scan()
    #expect(found.map(\.manifest.name) == ["Deep", "Nested", "Root"])
    #expect(artifacts(found, matching: "nest").map(\.manifest.name) == ["Nested"])
  }

  @Test func repeatedDiscoveryFindsManifestEditsAndDirectoryChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "DiscoverArtifacts-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let folder = root.appending(path: "one", directoryHint: .isDirectory)
    let manifest = LocalArtifact.manifestFile(in: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"name":"Before"}"#.utf8).write(to: manifest)
    let discovery = ArtifactDiscovery(project: root)
    #expect(await discovery.scan().map(\.manifest.name) == ["Before"])

    try Data(#"{"name":"Renamed"}"#.utf8).write(to: manifest)
    #expect(await discovery.scan().map(\.manifest.name) == ["Renamed"])

    let nested = folder.appending(path: "two", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data(#"{"name":"Nested"}"#.utf8).write(to: LocalArtifact.manifestFile(in: nested))
    #expect(await discovery.scan().map(\.manifest.name) == ["Nested", "Renamed"])

    try FileManager.default.removeItem(at: nested)
    #expect(await discovery.scan().map(\.manifest.name) == ["Renamed"])
  }
}
