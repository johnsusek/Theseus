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
    workspace.confinement = { _ in { AppletConfinement.apply(.confined, to: &$0, folder: applet, guide: "The guide") } }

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
    workspace.confinement = { folder in { AppletConfinement.apply(.confined, to: &$0, folder: folder, guide: "G") } }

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

    #expect(options.tools == AppletLaunchProfile.confined.tools)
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
    workspace.confinement = AppletConfinement.hook(guide: "G") { _ in .confined }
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
    let hook = AppletConfinement.hook(guide: "G") { _ in .confined }

    #expect(hook(LocalArtifacts.library.appending(path: "notes/applet", directoryHint: .isDirectory)) != nil)
    #expect(hook(LocalArtifacts.library) == nil)
    #expect(hook(URL(filePath: "/tmp/project")) == nil)
  }

  @Test func theHookAppliesTheProfileItIsGiven() throws {
    let applet = LocalArtifacts.library.appending(path: "notes/applet", directoryHint: .isDirectory)
    let open = AppletLaunchProfile(tools: ["Read", "Bash"], permissionMode: nil, settingSources: ["user"], loadsServers: true, loadsMemory: true)
    var asked: [URL] = []
    let hook = AppletConfinement.hook(guide: "G") { folder in
      asked.append(folder)
      return open
    }
    var options = SessionOptions(workingDirectory: applet)
    options.permissionMode = .plan
    options.extraArguments = ["--add-dir", "/tmp"]

    let confine = try #require(hook(applet))

    confine(&options)

    #expect(asked == [applet])
    #expect(options.tools == ["Read", "Bash"])
    #expect(options.permissionMode == .plan)
    #expect(options.settingSources == ["user"])
    #expect(!options.strictMcpConfig)
    #expect(options.environment["ENABLE_CLAUDEAI_MCP_SERVERS"] == nil)
    #expect(options.environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == nil)
    #expect(options.restricted)
    #expect(options.extraArguments.isEmpty)
  }

  @Test func eachScopeListsWhatTheOtherLeaves() {
    let docked = LocalArtifacts.library.appending(path: "scope-test-\(UUID().uuidString)/applet", directoryHint: .isDirectory)
    let project = URL(filePath: "/Users/someone/Code/Project", directoryHint: .isDirectory)
    let libraryName = ClaudePaths.projectFolderName(for: docked.path)

    #expect(SessionScope.dockedApplets.searches(libraryName))
    #expect(!SessionScope.dockedApplets.searches("-Users-someone-Code-Project"))
    #expect(!SessionScope.outsideLibrary.searches(libraryName))
    #expect(SessionScope.outsideLibrary.searches("-Users-someone-Code-Project"))
    #expect(SessionScope.outsideLibrary.includes(project))
    #expect(!SessionScope.outsideLibrary.includes(docked))
    // A library folder with no bundle.json is in neither: an applet moved to the Trash leaves its transcripts behind.
    #expect(!SessionScope.dockedApplets.includes(docked))
    #expect(!SessionScope.dockedApplets.includes(project))
  }

  @Test func projectFolderNamesFollowTheCLI() {
    #expect(ClaudePaths.projectFolderName(for: "/Users/john/Library/Application Support/Theseus/Applets/x_y/applet") == "-Users-john-Library-Application-Support-Theseus-Applets-x-y-applet")
    #expect(ClaudePaths.projectFolderName(for: "/tmp/caf\u{e9}") == "-tmp-caf-")
    #expect(ClaudePaths.projectFolderName(for: "/a/\u{1F600}") == "-a---")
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
