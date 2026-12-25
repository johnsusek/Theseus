import Foundation
import Testing
@testable import TheseusCore

@Suite struct AddToDockTests {
  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "add-to-dock-\(UUID().uuidString)", directoryHint: .isDirectory).standardizedFileURL
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// An applet named `name` in a new folder inside `project`.
  private func libraryItem(named name: String, in project: URL, web: Bool = false) throws -> URL {
    let folder = project.appending(path: "\(UUID().uuidString)", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder.appending(path: "items"), withIntermediateDirectories: true)
    try JSONEncoder().encode(Library.Item.Manifest(name: name)).write(to: folder.appending(path: web ? Library.Item.artifactManifest : Library.Item.appletManifest))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    try Data("[]".utf8).write(to: folder.appending(path: "pantry.json"))
    try Data("{}".utf8).write(to: folder.appending(path: "items/a1.json"))

    if web { try Data("<title>x</title>".utf8).write(to: folder.appending(path: "index.html")) }

    return folder
  }

  @Test func offeredForAnAppletInsideTheProject() throws {
    let project = try temporaryFolder()
    let folder = try libraryItem(named: "Pantry", in: project)

    #expect(AddToDock.isOffered(folder, project: project, isVouched: true))
  }

  /// An applet named `name` in a new entry of `library`.
  private func libraryApplet(named name: String, in library: URL) throws -> URL {
    let entry = library.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let made = try libraryItem(named: name, in: entry)
    let folder = entry.appending(path: "applet", directoryHint: .isDirectory)

    try FileManager.default.moveItem(at: made, to: folder)
    return folder
  }

  @Test func offeredForALibraryEntryWithNoBundle() throws {
    let library = try temporaryFolder()
    let folder = try libraryApplet(named: "Outreach", in: library)

    #expect(AddToDock.isOffered(folder, project: try temporaryFolder(), isVouched: true, library: library))
    #expect(!AddToDock.isOffered(folder, project: library, isVouched: false, library: library))
  }

  @Test func notOfferedForUnvouchedWebDockedOrManifestlessFolders() throws {
    let project = try temporaryFolder()
    let web = try libraryItem(named: "Page", in: project, web: true)
    let unvouched = try libraryItem(named: "Unvouched", in: project)
    let bare = try libraryItem(named: "Bare", in: project)
    let outside = try libraryItem(named: "Outside", in: try temporaryFolder())
    let library = try temporaryFolder()
    let docked = try libraryApplet(named: "Docked", in: library)
    let nested = try libraryItem(named: "Nested", in: docked)

    try Data("{}".utf8).write(to: AppletBundle.recordFile(in: AppletBundle.entry(of: docked)))
    try FileManager.default.removeItem(at: Library.Item.manifestFile(in: bare))

    #expect(!AddToDock.isOffered(web, project: project, isVouched: true))
    #expect(!AddToDock.isOffered(unvouched, project: project, isVouched: false))
    #expect(!AddToDock.isOffered(bare, project: project, isVouched: true))
    #expect(!AddToDock.isOffered(outside, project: project, isVouched: true))
    #expect(!AddToDock.isOffered(docked, project: project, isVouched: true, library: library))
    #expect(!AddToDock.isOffered(nested, project: project, isVouched: true, library: library))
    #expect(!AddToDock.isOffered(project, project: project, isVouched: true))
  }

  @Test func moveLeavesOneCopyInTheLibraryEntry() throws {
    let project = try temporaryFolder()
    let library = try temporaryFolder()
    let folder = try libraryItem(named: "Pantry Stock!", in: project)
    let kept = try AddToDock.move(folder, into: library)

    #expect(kept == library.appending(path: "pantry-stock/applet", directoryHint: .isDirectory).standardizedFileURL)
    #expect(FileManager.default.fileExists(atPath: kept.appending(path: "Main.swift").path))
    #expect(FileManager.default.fileExists(atPath: kept.appending(path: "pantry.json").path))
    #expect(FileManager.default.fileExists(atPath: kept.appending(path: "items/a1.json").path))
    #expect(try Library.Item.read(kept).manifest.name == "Pantry Stock!")
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.path) == ["pantry-stock"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.appending(path: "pantry-stock").path) == ["applet"])
  }

  @Test func moveNumbersTheIdOnAClash() throws {
    let project = try temporaryFolder()
    let library = try temporaryFolder()
    let first = try AddToDock.move(try libraryItem(named: "Pantry", in: project), into: library)
    let second = try AddToDock.move(try libraryItem(named: "Pantry", in: project), into: library)

    #expect(AppletBundle.id(of: first) == "pantry")
    #expect(AppletBundle.id(of: second) == "pantry-2")
    #expect(FileManager.default.fileExists(atPath: first.appending(path: "Main.swift").path))
  }

  @Test func aFailedMoveLeavesNoEmptyEntry() throws {
    let library = try temporaryFolder()
    let missing = try temporaryFolder().appending(path: "gone", directoryHint: .isDirectory)

    #expect(throws: (any Error).self) { try AddToDock.move(missing, into: library) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.path).isEmpty)
  }

  @Test func theLastShowingConversationWins() throws {
    let name = "add-to-dock-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    let shown = ShownApplets(defaults: defaults)
    let folder = URL(filePath: "/tmp/project/pantry", directoryHint: .isDirectory)

    #expect(shown.session(for: folder) == nil)

    shown.record(folder, session: "first")
    shown.record(URL(filePath: "/tmp/project/other", directoryHint: .isDirectory), session: "other")
    shown.record(URL(filePath: "/tmp/project/pantry/", directoryHint: .isDirectory), session: "second")

    #expect(shown.session(for: folder) == "second")
    #expect(ShownApplets(defaults: defaults).session(for: folder) == "second")

    shown.forget(folder)

    #expect(shown.session(for: folder) == nil)
    #expect(shown.session(for: URL(filePath: "/tmp/project/other", directoryHint: .isDirectory)) == "other")
  }
}
