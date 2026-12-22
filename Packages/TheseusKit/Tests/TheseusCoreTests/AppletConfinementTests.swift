import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
@testable import TheseusCore

@MainActor
@Suite struct AppletConfinementTests {
  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "app-confinement-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func remove(_ folder: URL) {
    do { try FileManager.default.removeItem(at: folder) } catch { Issue.record(error) }
  }

  private func workspace(root: URL) -> Workspace {
    Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"), sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), customModels: ModelServerCatalog.inside(root))
  }

  private func session(in folder: URL) -> Session { Session(id: "s", workingDirectory: folder, updatedAt: .now) }

  @Test func aConfinedFolderLaunchesWithFileToolsOnly() async throws {
    let root = try temporaryFolder()
    defer { remove(root) }
    let applet = root.appending(path: "applet", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applet, withIntermediateDirectories: true)
    try Data("Inventory of the house".utf8).write(to: applet.appending(path: "CLAUDE.md"))
    try await ProjectFolders.add(root, to: applet)
    let workspace = workspace(root: root)
    workspace.appendSystemPrompt = "Theseus"
    workspace.confinement = { _ in { AppletConfinement.apply(to: &$0, folder: applet, guide: "The guide") } }

    let options = try workspace.launchOptions(for: session(in: applet)) { _ in }

    #expect(options.tools == ["Read", "Write", "Edit", "Glob", "Grep", "AskUserQuestion"])
    #expect(options.settingSources == [])
    #expect(options.strictMcpConfig)
    #expect(options.restricted)
    #expect(options.permissionMode == .acceptEdits)
    #expect(!options.noSessionPersistence)
    #expect(options.includePartialMessages)
    #expect(options.environment["ENABLE_CLAUDEAI_MCP_SERVERS"] == "false")
    #expect(options.environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")
    #expect(options.environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1")
    #expect(options.appendSystemPrompt == "The guide\n\nInventory of the house")
    #expect(options.additionalDirectories.isEmpty)
    #expect(!options.extraArguments.contains("--add-dir"))
  }

  @Test func configureCannotUndoIt() throws {
    let root = try temporaryFolder()
    defer { remove(root) }
    let workspace = workspace(root: root)
    workspace.confinement = { folder in { AppletConfinement.apply(to: &$0, folder: folder, guide: "G") } }

    let options = try workspace.launchOptions(for: session(in: root)) {
      $0.tools = ["Bash"]
      $0.settingSources = ["user"]
      $0.strictMcpConfig = false
      $0.restricted = false
      $0.permissionMode = .bypassPermissions
      $0.noSessionPersistence = true
      $0.includePartialMessages = false
      $0.additionalDirectories = [URL(filePath: "/tmp")]
      $0.extraArguments = ["--add-dir", "/tmp", "--other"]
      $0.environment["ENABLE_CLAUDEAI_MCP_SERVERS"] = "true"
      $0.appendSystemPrompt = "Mine"
    }

    #expect(options.tools == AppletConfinement.tools)
    #expect(options.settingSources == [])
    #expect(options.strictMcpConfig && options.restricted)
    #expect(options.permissionMode == .acceptEdits)
    #expect(!options.noSessionPersistence && options.includePartialMessages)
    #expect(options.additionalDirectories.isEmpty)
    #expect(options.extraArguments == ["--other"])
    #expect(options.environment["ENABLE_CLAUDEAI_MCP_SERVERS"] == "false")
    #expect(options.appendSystemPrompt == "G")
  }

  @Test func anOrdinaryFolderIsUntouched() async throws {
    let root = try temporaryFolder()
    defer { remove(root) }
    let workspace = workspace(root: root)
    workspace.confinement = AppletConfinement.hook(guide: "G")
    workspace.appendSystemPrompt = "Plain"
    let project = root.appending(path: "project", directoryHint: .isDirectory)
    let notes = root.appending(path: "notes", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
    try await ProjectFolders.add(notes, to: project)

    let options = try workspace.launchOptions(for: session(in: project)) { _ in }

    #expect(options.tools == nil)
    #expect(options.settingSources == nil)
    #expect(!options.strictMcpConfig && !options.restricted)
    #expect(options.appendSystemPrompt == "Plain")
    #expect(options.extraArguments == ["--add-dir", notes.standardizedFileURL.path])
  }

  @Test func theHookAnswersForLibraryFoldersOnly() {
    let hook = AppletConfinement.hook(guide: "G")

    #expect(hook(LocalArtifacts.library.appending(path: "notes/applet", directoryHint: .isDirectory)) != nil)
    #expect(hook(LocalArtifacts.library) == nil)
    #expect(hook(URL(filePath: "/tmp/project")) == nil)
  }

  @Test func projectListsLeaveLibraryFoldersOut() {
    let applet = LocalArtifacts.library.appending(path: "house/applet", directoryHint: .isDirectory)
    let project = Project(path: URL(filePath: "/tmp/ordinary", directoryHint: .isDirectory))
    let inLibrary = Project(path: applet)

    for entry in [project, inLibrary] {
      let session = Session(id: entry.path.lastPathComponent, workingDirectory: entry.path, updatedAt: .now)
      session.transcriptFile = entry.path.appending(path: "a.jsonl")
      session.project = entry
      entry.sessions = [session]
    }

    let recent = recentProjects([project, inLibrary], open: [applet], opened: [applet.standardizedFileURL.path: .now]) { _ in true }
    let listed = projectEntries([project, inLibrary], open: [applet], query: "") { _ in true }

    #expect(recent.map(\.name) == ["ordinary"])
    #expect(listed.map(\.name) == ["ordinary"])
  }
}
