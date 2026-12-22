import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct SessionStoresTests {
  let root = URL.temporaryDirectory.appending(path: "SessionStoresTests-\(UUID())")
  var project: URL { root.appending(path: "project") }
  var stateDirectory: URL { root.appending(path: "state") }
  let tab = ViewerEntry(id: "docs", address: "https://example.com")

  func makeWorkspace() throws -> Workspace {
    let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "ClaudeWorkspaceTests/Fixtures/fake_claude.py")
    let installation = ClaudeInstallation(executable: fixture, searchPath: "/usr/bin:/bin")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appending(path: "projects"), withIntermediateDirectories: true)
    return Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"), sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), installation: installation, customModels: ModelServerCatalog.inside(root))
  }

  /// Gives `session` a tab, a draft and a prompt's attached paths.
  func keep(_ state: SessionStores, for session: String) {
    state.viewer[session] = ViewerState(tabs: [tab])
    state.drafts.setText("Draft of \(session)", for: .session(session))
    state.attachedPaths.record(["\(session).swift"], for: "\(session)-prompt", in: session)
  }

  @Test func aReloadForgetsTheStateOfSessionsWhoseTranscriptsAreGone() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let folder = root.appending(path: "projects/-project")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let message: JSONValue = ["type": "user", "cwd": .string(project.path), "timestamp": "2026-11-20T19:28:36.261Z", "message": ["role": "user", "content": "hi"]]
    try String(decoding: try JSONEncoder().encode(message), as: UTF8.self).appending("\n").write(to: folder.appending(path: "kept.jsonl"), atomically: true, encoding: .utf8)

    let workspace = try makeWorkspace()
    let state = SessionStores(directory: stateDirectory, workspace: workspace)
    keep(state, for: "kept")
    keep(state, for: "gone")
    state.drafts.setText("New", for: .newConversation(project: project))

    try await workspace.reload()
    await state.flush()

    let reloaded = SessionStores(directory: stateDirectory, workspace: try makeWorkspace())
    #expect(reloaded.sessionIds == ["kept"])
    #expect(reloaded.viewer["kept"]?.tabs == [tab])
    #expect(reloaded.drafts[.newConversation(project: project)].text == "New")
    #expect(reloaded.attachedPaths.byPrompt == ["kept-prompt": ["kept.swift"]])
  }

  @Test func closingASessionThatNeverRanForgetsItsState() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try makeWorkspace()
    let state = SessionStores(directory: stateDirectory, workspace: workspace)
    try await workspace.reload()
    let blank = try await workspace.start(in: project)
    keep(state, for: blank.id)
    keep(state, for: "other")
    #expect(state.sessionIds == [blank.id, "other"])

    try await workspace.close(blank)

    #expect(state.sessionIds == ["other"])
    #expect(state.viewer[blank.id] == nil)
    #expect(state.drafts[.session(blank.id)] == Draft())
  }

  @Test func forgettingASessionForgetsTheArtifactsItShowed() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let suite = "SessionStoresTests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let shown = ShownArtifacts(defaults: defaults)
    let state = SessionStores(directory: stateDirectory, workspace: try makeWorkspace(), shownArtifacts: shown)
    shown.record(project.appending(path: "Gone"), session: "gone")
    shown.record(project.appending(path: "Kept"), session: "kept")
    #expect(state.sessionIds == ["gone", "kept"])

    state.forget(["gone"])

    #expect(state.sessionIds == ["kept"])
    #expect(shown.session(for: project.appending(path: "Gone")) == nil)
    #expect(shown.session(for: project.appending(path: "Kept")) == "kept")
  }
}
