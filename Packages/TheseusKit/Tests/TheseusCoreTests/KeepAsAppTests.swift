import Foundation
import Testing
@testable import TheseusCore

@Suite struct KeepAsAppTests {
  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "keep-as-app-\(UUID().uuidString)", directoryHint: .isDirectory).standardizedFileURL
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// A native artifact named `name` in a new folder inside `project`.
  private func artifact(named name: String, in project: URL, web: Bool = false) throws -> URL {
    let folder = project.appending(path: "\(UUID().uuidString)", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder.appending(path: "items"), withIntermediateDirectories: true)
    try JSONEncoder().encode(LocalArtifact.Manifest(name: name)).write(to: LocalArtifact.manifestFile(in: folder))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    try Data("[]".utf8).write(to: folder.appending(path: "pantry.json"))
    try Data("{}".utf8).write(to: folder.appending(path: "items/a1.json"))

    if web { try Data("<title>x</title>".utf8).write(to: folder.appending(path: "index.html")) }

    return folder
  }

  @Test func offeredForANativeArtifactInsideTheProject() throws {
    let project = try temporaryFolder()
    let folder = try artifact(named: "Pantry", in: project)

    #expect(KeepAsApp.isOffered(folder, project: project, isVouched: true))
  }

  @Test func notOfferedForUnvouchedWebLibraryOrManifestlessFolders() throws {
    let project = try temporaryFolder()
    let web = try artifact(named: "Page", in: project, web: true)
    let unvouched = try artifact(named: "Unvouched", in: project)
    let bare = try artifact(named: "Bare", in: project)
    let outside = try artifact(named: "Outside", in: try temporaryFolder())
    let inLibrary = LocalArtifacts.library.appending(path: "kept/app", directoryHint: .isDirectory)

    try FileManager.default.removeItem(at: LocalArtifact.manifestFile(in: bare))

    #expect(!KeepAsApp.isOffered(web, project: project, isVouched: true))
    #expect(!KeepAsApp.isOffered(unvouched, project: project, isVouched: false))
    #expect(!KeepAsApp.isOffered(bare, project: project, isVouched: true))
    #expect(!KeepAsApp.isOffered(outside, project: project, isVouched: true))
    #expect(!KeepAsApp.isOffered(inLibrary, project: LocalArtifacts.library, isVouched: true))
    #expect(!KeepAsApp.isOffered(project, project: project, isVouched: true))
  }

  @Test func moveLeavesOneCopyInTheLibraryEntry() throws {
    let project = try temporaryFolder()
    let library = try temporaryFolder()
    let folder = try artifact(named: "Pantry Stock!", in: project)
    let kept = try KeepAsApp.move(folder, into: library)

    #expect(kept == library.appending(path: "pantry-stock/app", directoryHint: .isDirectory).standardizedFileURL)
    #expect(FileManager.default.fileExists(atPath: kept.appending(path: "Main.swift").path))
    #expect(FileManager.default.fileExists(atPath: kept.appending(path: "pantry.json").path))
    #expect(FileManager.default.fileExists(atPath: kept.appending(path: "items/a1.json").path))
    #expect(try LocalArtifact.read(kept).manifest.name == "Pantry Stock!")
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.path) == ["pantry-stock"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.appending(path: "pantry-stock").path) == ["app"])
  }

  @Test func moveNumbersTheIdOnAClash() throws {
    let project = try temporaryFolder()
    let library = try temporaryFolder()
    let first = try KeepAsApp.move(try artifact(named: "Pantry", in: project), into: library)
    let second = try KeepAsApp.move(try artifact(named: "Pantry", in: project), into: library)

    #expect(AppBundle.id(of: first) == "pantry")
    #expect(AppBundle.id(of: second) == "pantry-2")
    #expect(FileManager.default.fileExists(atPath: first.appending(path: "Main.swift").path))
  }

  @Test func aFailedMoveLeavesNoEmptyEntry() throws {
    let library = try temporaryFolder()
    let missing = try temporaryFolder().appending(path: "gone", directoryHint: .isDirectory)

    #expect(throws: (any Error).self) { try KeepAsApp.move(missing, into: library) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.path).isEmpty)
  }

  @Test func theLastShowingConversationWins() throws {
    let name = "keep-as-app-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    let shown = ShownArtifacts(defaults: defaults)
    let folder = URL(filePath: "/tmp/project/pantry", directoryHint: .isDirectory)

    #expect(shown.session(for: folder) == nil)

    shown.record(folder, session: "first")
    shown.record(URL(filePath: "/tmp/project/other", directoryHint: .isDirectory), session: "other")
    shown.record(URL(filePath: "/tmp/project/pantry/", directoryHint: .isDirectory), session: "second")

    #expect(shown.session(for: folder) == "second")
    #expect(ShownArtifacts(defaults: defaults).session(for: folder) == "second")

    shown.forget(folder)

    #expect(shown.session(for: folder) == nil)
    #expect(shown.session(for: URL(filePath: "/tmp/project/other", directoryHint: .isDirectory)) == "other")
  }
}
