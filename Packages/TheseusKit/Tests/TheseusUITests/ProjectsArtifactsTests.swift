import Foundation
import Testing
import TheseusCore
@testable import TheseusUI

struct ProjectsArtifactsTests {
  /// A web artifact named `name` in a folder that need not exist.
  func page(_ name: String, at path: String) -> LocalArtifact { LocalArtifact(folder: URL(filePath: path, directoryHint: .isDirectory), manifest: .init(name: name)) }

  func listed(_ name: String, at path: String, project: String? = nil) -> ListedArtifact {
    ListedArtifact(artifact: page(name, at: path), projectPath: project.map { URL(filePath: "/tmp/\($0)", directoryHint: .isDirectory) }, projectName: project)
  }

  @Test func listsEachArtifactOnceUnderTheDeepestProject() {
    let shared = page("Shared", at: "/tmp/outer/inner/shared")
    let outer = ProjectArtifacts(path: URL(filePath: "/tmp/outer"), name: "outer", artifacts: [page("Top", at: "/tmp/outer/top"), shared])
    let inner = ProjectArtifacts(path: URL(filePath: "/tmp/outer/inner"), name: "inner", artifacts: [shared])
    let library = page("Burn", at: "/tmp/library/burn/app")
    let found = listedArtifacts([outer, inner], library: [library])

    #expect(found.map(\.name) == ["Burn", "Shared", "Top"])
    #expect(found.map(\.projectName) == [nil, "inner", "outer"])
  }

  @Test func libraryArtifactsBelongToNoProject() {
    let library = page("Burn", at: "/tmp/home/burn")
    let found = listedArtifacts([ProjectArtifacts(path: URL(filePath: "/tmp/home"), name: "home", artifacts: [library])], library: [library])

    #expect(found.count == 1)
    #expect(found.first?.projectPath == nil)
  }

  @Test func findsByNameOrProject() {
    let all = [listed("Wire Names Diff", at: "/tmp/a/wire", project: "ClaudeEngine"), listed("Résumé", at: "/tmp/b/cv", project: "Site"), listed("Usage Burn", at: "/tmp/c/burn")]
    let found = { (query: String) in artifactRows(all, matching: query, order: ArtifactOrder(column: .name, ascending: true), updated: [:]).map(\.name) }

    #expect(found("") == ["Résumé", "Usage Burn", "Wire Names Diff"])
    #expect(found("engine") == ["Wire Names Diff"])
    #expect(found("resume ") == ["Résumé"])
    #expect(found("nothing").isEmpty)
  }

  @Test func ordersByTheClickedColumn() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let all = [listed("b", at: "/tmp/p/b", project: "Zeta"), listed("a", at: "/tmp/p/a", project: "Alpha"), listed("c", at: "/tmp/p/c")]
    let updated = ["/tmp/p/a": now.addingTimeInterval(-60), "/tmp/p/b": now]
    let rows = { (column: ArtifactColumn, ascending: Bool) in artifactRows(all, matching: "", order: ArtifactOrder(column: column, ascending: ascending), updated: updated).map(\.name) }

    #expect(rows(.updated, false) == ["b", "a", "c"])
    #expect(rows(.updated, true) == ["c", "a", "b"])
    #expect(rows(.name, false) == ["c", "b", "a"])
    #expect(rows(.project, true) == ["c", "a", "b"])
    // Every one is a page, so the names break the tie either way.
    #expect(rows(.kind, false) == ["a", "b", "c"])
  }

  @Test func appletsSortBeforePages() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ProjectsArtifactsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
    try Data(#"{"name":"z"}"#.utf8).write(to: folder.appending(path: "applet.json"))

    let applet = ListedArtifact(artifact: LocalArtifact(folder: folder, manifest: .init(name: "z")), projectPath: nil, projectName: nil)
    let all = [listed("a", at: "/tmp/p/a"), applet]

    #expect(applet.artifact.isApplet)
    #expect(artifactRows(all, matching: "", order: ArtifactOrder(column: .kind, ascending: true), updated: [:]).map(\.name) == ["z", "a"])
    #expect(artifactRows(all, matching: "", order: ArtifactOrder(column: .kind, ascending: false), updated: [:]).map(\.name) == ["a", "z"])
  }

  @Test func lastChangeIsTheNewestFileOrTheFolder() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ProjectsArtifactsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let old = Date(timeIntervalSince1970: 1_700_000_000)
    let new = Date(timeIntervalSince1970: 1_700_000_600)
    let page = folder.appending(path: "index.html")
    let data = folder.appending(path: "data.json")
    try Data("<p>".utf8).write(to: page)
    try Data("{}".utf8).write(to: data)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: page.path)
    try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: data.path)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)

    #expect(lastChange(of: folder) == new)
    #expect(lastChange(of: folder.appending(path: "gone")) == nil)
  }

  @Test func anOrderSavedWithoutANewerFieldKeepsTheRest() throws {
    let order = try JSONDecoder().decode(ArtifactOrder.self, from: Data(#"{"column": "name"}"#.utf8))

    #expect(order == ArtifactOrder(column: .name, ascending: false))
  }
}
