import CoreServices
import Foundation
import Testing
@testable import TheseusCore

@MainActor
@Suite struct LibraryItemTests {
  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "LibraryItemTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: ".hidden"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: ArtifactRoutes.dataFolder(of: folder), withIntermediateDirectories: true)
    try Data("<title>Page</title>".utf8).write(to: folder.appending(path: "index.html"))
    try Data("{\"a\":1}".utf8).write(to: data(folder, "notes.json"))
    try Data("secret".utf8).write(to: folder.appending(path: ".hidden/key"))
    return folder
  }

  private func data(_ folder: URL, _ name: String) -> URL { ArtifactRoutes.dataFolder(of: folder).appending(path: name) }

  private func reply(_ method: String, _ path: String, body: String = "", in folder: URL) -> ArtifactReply {
    ArtifactRoutes.reply(method: method, path: path, body: Data(body.utf8), folder: folder)
  }

  private func status(_ reply: ArtifactReply) -> Int? {
    if case .asset = reply { return 200 }
    guard case .response(let status, _, _) = reply else { return nil }
    return status
  }

  @Test func appletsNeedTheirOwnProjectSubfolder() throws {
    let project = FileManager.default.temporaryDirectory.appending(path: "AppletLocation-\(UUID().uuidString)")
    let folder = project.appending(path: "applets/Pantry")
    let elsewhere = project.appending(path: "Other")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: project) } }

    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let link = project.appending(path: "applets/Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)

    #expect(Library.Item.isAppletFolder(folder, in: project))
    #expect(!Library.Item.isAppletFolder(project, in: project))
    #expect(!Library.Item.isAppletFolder(elsewhere, in: project))
    #expect(!Library.Item.isAppletFolder(link, in: project))
    #expect(!Library.Item.isAppletFolder(folder.appending(path: "Nested"), in: project))
  }

  @Test func manifestIconRoundTrips() throws {
    let icon = Library.Item.Manifest.Icon(symbol: "carrot.fill", rendering: "palette", colors: ["white", "#FF9500"], gradient: true, variable: 0.4, variableMode: "draw", background: ["orange", "red"], scale: 1.1)
    let manifest = Library.Item.Manifest(name: "Pantry", icon: icon)
    let decoded = try JSONDecoder().decode(Library.Item.Manifest.self, from: JSONEncoder().encode(manifest))
    let plain = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name":"Pantry"}"#.utf8))
    let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Library.Item.Manifest(name: "Pantry"))) as? [String: String])

    #expect(decoded == manifest)
    #expect(plain.icon == nil)
    #expect(json == ["name": "Pantry"])
  }

  @Test func aBackgroundIsOneColorOrAList() throws {
    let one = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name":"A","icon":{"background":"teal"}}"#.utf8))
    let two = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name":"A","icon":{"background":["teal","blue"]}}"#.utf8))
    let written = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(one)) as? [String: Any])

    #expect(one.icon?.background == ["teal"])
    #expect(two.icon?.background == ["teal", "blue"])
    #expect((written["icon"] as? [String: Any])?["background"] as? String == "teal")
  }

  @Test func anUnknownColorStillDecodes() throws {
    let manifest = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name":"A","icon":{"symbol":"star","background":"chartreuse"}}"#.utf8))

    #expect(manifest.icon?.background == ["chartreuse"])
    #expect(AppletColor("chartreuse") == nil)
    #expect(AppletColor("indigo") == .system(.indigo))
    #expect(AppletColor("#ff0000") == .rgb(red: 1, green: 0, blue: 0))
    #expect(AppletColor("#ff00") == nil)
    #expect(AppletColor("#+12345") == nil)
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
    #expect(try String(contentsOf: data(folder, "notes.json"), encoding: .utf8) == "{\"a\":2}")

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

    let notes = data(folder, "notes.json")
    try manager.createSymbolicLink(at: data(folder, "alias.json"), withDestinationURL: notes)

    #expect(status(reply("GET", "/_data/alias.json", in: folder)) == 404)
    #expect(status(reply("PUT", "/_data/alias.json", body: "[]", in: folder)) == 403)
    #expect(try String(contentsOf: notes, encoding: .utf8) == "{\"a\":1}")
    #expect(status(reply("PUT", "/_data/new.json", body: "[]", in: folder)) == 204)
  }

  @Test func dataFilesLiveOnlyInTheDataFolder() throws {
    let folder = try folder()
    let manager = FileManager.default
    defer { #expect(throws: Never.self) { try manager.removeItem(at: folder) } }

    try Data("# Instructions".utf8).write(to: folder.appending(path: "CLAUDE.md"))
    try Data("{}".utf8).write(to: folder.appending(path: "package.json"))

    #expect(ArtifactRoutes.dataFiles(in: folder).files.keys.sorted() == ["notes.json"])
    #expect(try ArtifactRoutes.readData("package.json", in: folder) == nil)
    #expect(status(reply("GET", "/_data/CLAUDE.md", in: folder)) == 404)

    try ArtifactRoutes.writeData("CLAUDE.md", Data("# Data".utf8), in: folder)
    #expect(try String(contentsOf: folder.appending(path: "CLAUDE.md"), encoding: .utf8) == "# Instructions")
    #expect(try String(contentsOf: data(folder, "CLAUDE.md"), encoding: .utf8) == "# Data")
  }

  @Test func theDataFolderIsMadeOnTheFirstWrite() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.removeItem(at: ArtifactRoutes.dataFolder(of: folder))
    #expect(ArtifactRoutes.dataFiles(in: folder) == ArtifactRoutes.Snapshot())
    #expect(try ArtifactRoutes.readData("notes.json", in: folder) == nil)

    try ArtifactRoutes.writeData("notes.json", Data("[1]".utf8), in: folder)
    #expect(ArtifactRoutes.dataFiles(in: folder).files == ["notes.json": Data("[1]".utf8)])
  }

  @Test func aSymlinkedDataFolderIsRefused() throws {
    let folder = try folder()
    let elsewhere = URL(filePath: folder.path + "-elsewhere", directoryHint: .isDirectory)
    let manager = FileManager.default
    try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    defer { for directory in [folder, elsewhere] { #expect(throws: Never.self) { try manager.removeItem(at: directory) } } }

    try Data("[1]".utf8).write(to: elsewhere.appending(path: "notes.json"))
    try manager.removeItem(at: ArtifactRoutes.dataFolder(of: folder))
    try manager.createSymbolicLink(at: ArtifactRoutes.dataFolder(of: folder), withDestinationURL: elsewhere)

    #expect(ArtifactRoutes.dataFiles(in: folder).listingFailure != nil)
    #expect(throws: (any Error).self) { try ArtifactRoutes.readData("notes.json", in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.writeData("other.json", Data("[2]".utf8), in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.saveBatch(["notes.json": nil], replacing: ["notes.json": Data("[1]".utf8)], in: folder) }
    #expect(status(reply("GET", "/_data/notes.json", in: folder)) == 404)
    #expect(status(reply("PUT", "/_data/other.json", body: "[]", in: folder)) == 403)
    #expect(try manager.contentsOfDirectory(atPath: elsewhere.path) == ["notes.json"])
  }

  @Test func onlyAnAppletManifestMakesAnApplet() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.removeItem(at: folder.appending(path: "index.html"))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    try Data(#"{"name":"Fixture"}"#.utf8).write(to: folder.appending(path: "artifact.json"))
    #expect(!Library.Item.isApplet(folder))
    #expect(try !Library.Item.read(folder).isApplet)

    let applet = try Library.Item.adopt(folder, applet: true)
    #expect(applet.isApplet)
    #expect(Library.Item.manifestFile(in: folder).lastPathComponent == "applet.json")
  }

  @Test func appletDataFilesAreNamedJSON() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try Data("{}".utf8).write(to: data(folder, "bad name.json"))
    try ArtifactRoutes.writeData("todo-list.json", Data("[1]".utf8), in: folder)
    #expect(throws: (any Error).self) { try ArtifactRoutes.writeData("todo.json", Data("[1".utf8), in: folder) }
    #expect(throws: (any Error).self) { try ArtifactRoutes.writeData("../todo.json", Data("[1]".utf8), in: folder) }
    #expect(ArtifactRoutes.dataFiles(in: folder).files == ["notes.json": Data("{\"a\":1}".utf8), "todo-list.json": Data("[1]".utf8)])
  }

  @Test func theManifestIsReservedAcrossDataRoutes() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let manifest = Data(#"{"name":"Fixture"}"#.utf8)
    let file = Library.Item.manifestFile(in: folder)
    try manifest.write(to: file)

    for name in ["artifact.json", "ARTIFACT.json", "applet.json"] {
      #expect(ArtifactRoutes.dataFile(name, in: folder) == nil)
      #expect(throws: ToolFailure.self) { try ArtifactRoutes.readData(name, in: folder) }
      #expect(throws: ToolFailure.self) { try ArtifactRoutes.saveData(name, Data("{}".utf8), replacing: manifest, in: folder) }
      #expect(status(reply("GET", "/_data/\(name)", in: folder)) == 404)
      #expect(status(reply("PUT", "/_data/\(name)", body: "{}", in: folder)) == 404)
    }

    #expect(ArtifactRoutes.dataFiles(in: folder).files.keys.sorted() == ["notes.json"])
    #expect(try Data(contentsOf: file) == manifest)
  }

  @Test func unreadableAppletDataSurvivesAnEdit() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let file = data(folder, "notes.json")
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

  @Test func anAppletSaveCanRetryAfterWritePermissionReturns() throws {
    let folder = try folder()
    let dataFolder = ArtifactRoutes.dataFolder(of: folder)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataFolder.path)
      #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
    }

    let original = Data("[1]".utf8)
    let edit = Data("[2]".utf8)
    try ArtifactRoutes.writeData("notes.json", original, in: folder)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dataFolder.path)
    #expect(throws: (any Error).self) { try ArtifactRoutes.saveData("notes.json", edit, replacing: original, in: folder) }
    #expect(ArtifactRoutes.dataFiles(in: folder).files["notes.json"] == original)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataFolder.path)
    try ArtifactRoutes.saveData("notes.json", edit, replacing: original, in: folder)
    #expect(ArtifactRoutes.dataFiles(in: folder).files["notes.json"] == edit)
    #expect(throws: ToolFailure.self) { try ArtifactRoutes.saveData("notes.json", Data("[3]".utf8), replacing: original, in: folder) }
  }

  @Test func adoptWritesAManifestOnce() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let artifact = try Library.Item.adopt(folder, applet: false)
    #expect(artifact.manifest.name == folder.lastPathComponent)
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "artifact.json").path))
    #expect(try Library.Item.adopt(folder, applet: false) == artifact)
  }

  private func decode(name: String) throws -> Library.Item.Manifest {
    try JSONDecoder().decode(Library.Item.Manifest.self, from: JSONEncoder().encode(Library.Item.Manifest(name: name)))
  }

  private func failure(name: String) -> String? {
    do {
      _ = try decode(name: name)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  @Test func aManifestNameIsShortAndPlain() throws {
    #expect(try decode(name: String(repeating: "é", count: 64)).name.count == 64)
    #expect(try decode(name: "Tip Calc 🧮").name == "Tip Calc 🧮")
    #expect(failure(name: String(repeating: "a", count: 65)) == "The manifest's name is longer than 64 characters.")
    #expect(failure(name: "Tip\nCalc") == "The manifest's name holds a line break (U+000A).")
    #expect(failure(name: "Tip\u{2028}Calc") == "The manifest's name holds a line break (U+2028).")
    #expect(failure(name: "Tip\u{0007}Calc") == "The manifest's name holds a control or format character (U+0007).")
    #expect(failure(name: "Tip\u{202E}Calc") == "The manifest's name holds a control or format character (U+202E).")
    #expect(failure(name: "Tip\u{200B}Calc") == "The manifest's name holds a control or format character (U+200B).")
  }

  @Test func adoptNamesAnyFolderValidly() throws {
    let parent = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    for (name, expected) in [(String(repeating: "x", count: 100), String(repeating: "x", count: 64)), ("Tip\u{202E}\nCalc\u{2028}", "TipCalc")] {
      let folder = parent.appending(path: name, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("<title>Page</title>".utf8).write(to: folder.appending(path: "index.html"))

      #expect(try Library.Item.adopt(folder, applet: false).manifest.name == expected)
      #expect(try Library.Item.read(folder).manifest.name == expected)
    }
  }

  @Test func aManifestOver64KBIsNotRead() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let file = Library.Item.manifestFile(in: folder)
    let padding = String(repeating: " ", count: 64 << 10)
    try Data(#"{"name":"Fixture"}"#.utf8).write(to: file)
    #expect(try Library.Item.manifestData(in: folder) == Data(#"{"name":"Fixture"}"#.utf8))

    try Data(#"{"name":"Fixture"}\#(padding)"#.utf8).write(to: file)
    #expect(throws: ToolFailure.self) { try Library.Item.manifestData(in: folder) }
    #expect(throws: ToolFailure.self) { try Library.Item.read(folder) }
    #expect(throws: CocoaError.self) { try Library.Item.manifestData(in: folder.appending(path: "missing")) }
  }

  @Test func aDataFileOver1MBIsAFailureAndNotHeld() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let big = Data("[1\(String(repeating: " ", count: 1 << 20))]".utf8)
    try big.write(to: data(folder, "big.json"))

    let snapshot = ArtifactRoutes.dataFiles(in: folder)
    #expect(snapshot.files["big.json"] == nil)
    #expect(snapshot.failures["big.json"] == "it is larger than 1 MB")
    #expect(snapshot.files["notes.json"] == Data("{\"a\":1}".utf8))
    #expect(throws: ToolFailure.self) { try ArtifactRoutes.readData("big.json", in: folder) }
    #expect(throws: ToolFailure.self) { try ArtifactRoutes.saveData("big.json", Data("[]".utf8), replacing: big, in: folder) }
    #expect(status(reply("GET", "/_data/big.json", in: folder)) == 200)
  }

  @Test func dataFilesPast10MBAreFailures() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.removeItem(at: data(folder, "notes.json"))
    let body = Data("\"\(String(repeating: "a", count: 999_998))\"".utf8)
    let names = (10...21).map { "file\($0).json" }

    for name in names { try body.write(to: data(folder, name)) }

    let snapshot = ArtifactRoutes.dataFiles(in: folder)
    #expect(snapshot.files.keys.sorted() == Array(names.prefix(10)))
    #expect(snapshot.failures == Dictionary(uniqueKeysWithValues: names.dropFirst(10).map { ($0, ArtifactRoutes.folderLimitFailure) }))
  }

  @Test func addressesAreStablePerFolder() throws {
    let folder = try folder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let artifact = try Library.Item.adopt(folder, applet: false)
    #expect(artifact.url.absoluteString == "artifact://\(artifact.id)/")
    #expect(artifact.id == Library.Item.id(for: URL(filePath: folder.path + "/")))
    #expect(artifact.id != Library.Item.id(for: folder.appending(path: "other")))
  }

  @Test func discoveryIgnoresUnrelatedChanges() {
    let fileEdit = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)
    let directoryMove = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemRenamed)

    #expect(affectsLibraryDiscovery("artifact.json", flags: fileEdit))
    #expect(affectsLibraryDiscovery("a/b/c/artifact.json", flags: fileEdit))
    #expect(affectsLibraryDiscovery("a/b/c/applet.json", flags: fileEdit))
    #expect(affectsLibraryDiscovery("a/b/c", flags: directoryMove))
    #expect(affectsLibraryDiscovery("a/b/c/d/artifact.json", flags: fileEdit))
    #expect(affectsLibraryDiscovery("a/b/c/d", flags: directoryMove))
    #expect(!affectsLibraryDiscovery(".claude/triggers/report.md", flags: fileEdit))
    #expect(!affectsLibraryDiscovery("node_modules/a", flags: directoryMove))
    #expect(!affectsLibraryDiscovery("a/index.html", flags: fileEdit))
  }

  @Test func findsManifestsBelowRootsButNotInHiddenOrDependencyFolders() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "FindArtifacts-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    for (path, name) in [("", "Root"), ("a/b", "Nested"), ("node_modules/x", "Dependency"), (".hidden", "Hidden"), ("a/b/c/d", "Deep")] {
      let folder = root.appending(path: path, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("{\"name\":\"\(name)\"}".utf8).write(to: folder.appending(path: "artifact.json"))
    }

    let found = await LibraryDiscovery(project: root).scan()
    #expect(found.map(\.manifest.name) == ["Deep", "Nested", "Root"])
    #expect(libraryItems(found, matching: "nest").map(\.manifest.name) == ["Nested"])
  }

  @Test func repeatedDiscoveryFindsManifestEditsAndDirectoryChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "DiscoverArtifacts-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let folder = root.appending(path: "one", directoryHint: .isDirectory)
    let manifest = Library.Item.manifestFile(in: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"name":"Before"}"#.utf8).write(to: manifest)
    let discovery = LibraryDiscovery(project: root)
    #expect(await discovery.scan().map(\.manifest.name) == ["Before"])

    try Data(#"{"name":"Renamed"}"#.utf8).write(to: manifest)
    #expect(await discovery.scan().map(\.manifest.name) == ["Renamed"])

    let nested = folder.appending(path: "two", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data(#"{"name":"Nested"}"#.utf8).write(to: Library.Item.manifestFile(in: nested))
    #expect(await discovery.scan().map(\.manifest.name) == ["Nested", "Renamed"])

    try FileManager.default.removeItem(at: nested)
    #expect(await discovery.scan().map(\.manifest.name) == ["Renamed"])
  }
}
