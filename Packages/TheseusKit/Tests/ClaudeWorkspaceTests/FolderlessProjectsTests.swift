import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct FolderlessProjectsTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "folderless-\(UUID().uuidString)")
  var recordsDirectory: URL { root.appending(path: "records") }
  var sessionsDirectory: URL { root.appending(path: "sessions") }

  struct Denied: Error {}

  func makeWorkspace() throws -> Workspace {
    try FileManager.default.createDirectory(at: root.appending(path: "projects"), withIntermediateDirectories: true)
    let script = try #require(Bundle.module.url(forResource: "fake_claude", withExtension: "py", subdirectory: "Fixtures"))
    return Workspace(recordsDirectory: recordsDirectory, projectsDirectory: root.appending(path: "projects"), sessionsDirectory: sessionsDirectory, desktopSessionsDirectory: root.appending(path: "desktop"), globalConfig: root.appending(path: "claude.json"), installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"), customModels: ModelServers())
  }

  func writeTranscript(_ id: String, cwd: URL) throws {
    let folder = root.appending(path: "projects/-\(cwd.lastPathComponent)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let line: JSONValue = ["type": "user", "uuid": "u", "cwd": .string(cwd.path), "message": ["role": "user", "content": "hi"]]
    try (String(decoding: JSONEncoder().encode(line), as: UTF8.self) + "\n").write(to: folder.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
  }

  func until(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition())
  }

  func removeRoot() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

  @Test func listsBeforeAnyConversationAndAfterARelaunch() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "  Taxes 2026 ")

    #expect(project.name == "Taxes 2026")
    #expect(project.path.path == recordsDirectory.appending(path: "Projects/Taxes 2026").standardizedFileURL.path)
    #expect(workspace.projects.map(\.name) == ["Taxes 2026"])

    let relaunched = try makeWorkspace()
    try await relaunched.reload()
    #expect(relaunched.projects.map(\.name) == ["Taxes 2026"])

    try writeTranscript("a", cwd: project.path)
    try await relaunched.reload()
    #expect(relaunched.projects.map(\.name) == ["Taxes 2026"])
    #expect(relaunched.projects.first?.sessions.map(\.id) == ["a"])
  }

  @Test func listsBeforeTheCLIHasAProjectsFolder() async throws {
    defer { removeRoot() }
    try makeWorkspace().createProject(named: "Trip")
    let relaunched = try makeWorkspace()
    try FileManager.default.removeItem(at: root.appending(path: "projects"))

    await #expect(throws: (any Error).self) { try await relaunched.reload() }
    #expect(relaunched.projects.map(\.name) == ["Trip"])
  }

  @Test func listsOnlyFolders() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    try workspace.createProject(named: "Trip")
    let projects = workspace.folderless.directory
    let elsewhere = root.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: projects.appending(path: "Link"), withDestinationURL: elsewhere)
    try Data().write(to: projects.appending(path: "file.txt"))

    try await workspace.reload()

    #expect(workspace.projects.map(\.name) == ["Trip"])
  }

  @Test(arguments: [
    ("", FolderlessProjects.NameProblem.empty), ("   ", .empty), ("a/b", .invalid), ("a:b", .invalid), (".hidden", .invalid), ("..", .invalid), ("a\nb", .invalid), ("a\r\nb", .invalid), (String(repeating: "é", count: 128), .invalid)
  ])
  func refusesNamesNoFolderCanHave(name: String, problem: FolderlessProjects.NameProblem) throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()

    #expect(throws: problem) { try workspace.createProject(named: name) }
    #expect(workspace.projects.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: workspace.folderless.directory.path))
  }

  @Test func refusesATakenName() throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    try workspace.createProject(named: "Taxes")

    #expect(throws: FolderlessProjects.NameProblem.taken) { try workspace.createProject(named: " Taxes") }
    #expect(workspace.projects.count == 1)
  }

  @Test(arguments: [("A B", "A-B"), ("A B", "a.b"), ("Q&A", "Q A"), ("税金", "旅行"), ("🏝", "税金")])
  func refusesANameTheCLIWouldKeepInAnotherProjectsFolder(existing: String, name: String) throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    try workspace.createProject(named: existing)

    #expect(throws: FolderlessProjects.NameProblem.taken) { try workspace.createProject(named: name) }
    #expect(workspace.projects.map(\.name) == [existing])

    try workspace.createProject(named: existing + " 2")
    #expect(workspace.projects.count == 2)
  }

  @Test func matchesOnlyDirectChildrenByPath() {
    let folderless = FolderlessProjects(recordsDirectory: recordsDirectory)
    let project = folderless.directory.appending(path: "Trip")

    #expect(folderless.contains(project))
    #expect(!folderless.contains(folderless.directory))
    #expect(!folderless.contains(project.appending(path: "photos")))
    #expect(!folderless.contains(project.appending(path: "../..")))
    #expect(!folderless.contains(recordsDirectory.appending(path: "Projects2/Trip")))
    #expect(folderless.project(holding: project.appending(path: "photos/a.png"))?.lastPathComponent == "Trip")
    #expect(folderless.project(holding: recordsDirectory) == nil)
  }

  @Test func startsWithoutAskingForTrustOnlyInAProjectsOwnFolder() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    let inside = project.path.appending(path: "photos")
    let elsewhere = root.appending(path: "elsewhere")
    let link = workspace.folderless.directory.appending(path: "Link")

    for folder in [inside, elsewhere] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
    var asked: [String] = []
    workspace.authorizeLaunch = { folder in
      asked.append(folder.path)
      throw Denied()
    }

    let session = try await workspace.start(in: project.path)
    #expect(asked.isEmpty)
    try await workspace.close(session)

    for folder in [inside, link, workspace.folderless.directory] {
      await #expect(throws: Denied.self) { try await workspace.start(in: folder) }
    }

    #expect(asked == [inside, elsewhere, workspace.folderless.directory].map { $0.resolvingSymlinksInPath().path })
  }

  @Test func asksForTrustWhenTheProjectsFolderIsASymlink() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let elsewhere = root.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: elsewhere.appending(path: "Trip"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: workspace.folderless.directory, withDestinationURL: elsewhere)
    workspace.authorizeLaunch = { _ in throw Denied() }

    await #expect(throws: Denied.self) { try await workspace.start(in: workspace.folderless.directory.appending(path: "Trip")) }
  }

  @Test func deletingTrashesTheFolderAndArchivesTheConversations() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    let kept = try workspace.createProject(named: "Taxes")
    try writeTranscript("a", cwd: project.path)
    try writeTranscript("b", cwd: kept.path)
    try await workspace.reload()
    let idle = try await workspace.start(in: project.path)
    let live = try #require(idle.live)

    try workspace.trashFolder(of: project) { try FileManager.default.removeItem(at: $0) }
    try await workspace.archiveDeleted(project)
    try await until { !live.isRunning }

    #expect(!FileManager.default.fileExists(atPath: project.path.path))
    #expect(workspace.session("a")?.isArchived == true)
    #expect(workspace.session("b")?.isArchived == false)

    let relaunched = try makeWorkspace()
    try await relaunched.reload()
    #expect(relaunched.session("a")?.isArchived == true)
    #expect(relaunched.projects.filter { FileManager.default.fileExists(atPath: $0.path.path) }.map(\.name) == ["Taxes"])
  }

  @Test func deletingAnEmptyProjectUnlistsIt() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")

    try workspace.trashFolder(of: project) { try FileManager.default.removeItem(at: $0) }
    try await workspace.archiveDeleted(project)

    #expect(workspace.projects.isEmpty)
  }

  @Test func aFailedTrashChangesNothing() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    try writeTranscript("a", cwd: project.path)
    try await workspace.reload()

    #expect(throws: Denied.self) { try workspace.trashFolder(of: project) { _ in throw Denied() } }

    #expect(FileManager.default.fileExists(atPath: project.path.path))
    #expect(workspace.projects.map(\.name) == ["Trip"])
    #expect(workspace.session("a")?.isArchived == false)
  }

  @Test func refusesToDeleteWhileAConversationWorks() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    let session = try await workspace.start(in: project.path)
    let live = try #require(session.live)
    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }

    #expect(throws: ProjectDeletionError.running) { try workspace.trashFolder(of: project) { _ in Issue.record("The folder moved") } }

    #expect(live.isRunning)
    try await workspace.close(session)
  }

  @Test func refusesToDeleteWhileAConversationStarts() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    let starting = Task { try await workspace.start(in: project.path) }

    while project.sessions.isEmpty { await Task.yield() }

    #expect(project.sessions.first?.live?.initializeInfo == nil)
    #expect(throws: ProjectDeletionError.running) { try workspace.trashFolder(of: project) { _ in Issue.record("The folder moved") } }

    try await workspace.close(starting.value)
  }

  @Test func conversationsInASubfolderCountAsTheProjects() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    try writeTranscript("a", cwd: project.path.appending(path: "photos"))
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    session.owner = SessionOwner(pid: 1, status: "idle")

    #expect(throws: ProjectDeletionError.openElsewhere) { try workspace.trashFolder(of: project) { _ in Issue.record("The folder moved") } }

    session.owner = nil
    try workspace.trashFolder(of: project) { try FileManager.default.removeItem(at: $0) }
    try await workspace.archiveDeleted(project)

    #expect(session.isArchived)
  }

  @Test func aMissingProjectFolderIsNotTrusted() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    try FileManager.default.removeItem(at: project.path)
    workspace.authorizeLaunch = { _ in throw Denied() }

    await #expect(throws: Denied.self) { try await workspace.start(in: project.path) }
  }

  @Test func refusesToDeleteWhileAnotherProcessHasAConversationOpen() async throws {
    defer { removeRoot() }
    let workspace = try makeWorkspace()
    let project = try workspace.createProject(named: "Trip")
    try writeTranscript("a", cwd: project.path)
    try await workspace.reload()
    try #require(workspace.session("a")).owner = SessionOwner(pid: 1, status: "idle")

    #expect(throws: ProjectDeletionError.openElsewhere) { try workspace.trashFolder(of: project) { _ in Issue.record("The folder moved") } }
  }
}
