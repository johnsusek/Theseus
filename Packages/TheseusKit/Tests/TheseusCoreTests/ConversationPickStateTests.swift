import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct ConversationPickStateTests {
  let models: [InitializeInfo.Model]

  init() throws {
    models = [
      try FavoritesTests.model("opus", "Opus", efforts: ["low", "high"], resolved: "claude-opus-5-5"),
      try FavoritesTests.model("sonnet", "Sonnet", efforts: ["low", "high"], resolved: "claude-sonnet-5-5"),
      try FavoritesTests.model("haiku", "Haiku", efforts: nil, resolved: "claude-haiku-5-5")
    ]
  }

  @Test func pendingPicksStayVisibleUntilAllHaveAnswered() throws {
    let session = Session(id: "conversation", workingDirectory: .temporaryDirectory, updatedAt: .now)
    session.settings = SessionSettings(model: "opus", effort: "low", permissionMode: .default)
    let state = ConversationPickState()

    state.begin { $0.effort = "high" }
    state.begin { $0.permissionMode = .plan }
    let applied = state.applied(to: session, among: models)
    #expect(applied.settings.effort == "low")
    #expect(applied.model?.value == "opus")
    #expect(state.displayed(applied, among: models, draft: "").settings.effort == "high")

    state.finish()
    let pending = state.displayed(applied, among: models, draft: "")
    #expect(pending.settings.effort == "high")
    #expect(pending.settings.permissionMode == .plan)

    session.settings.permissionMode = .plan
    state.finish()
    let finished = state.displayed(state.applied(to: session, among: models), among: models, draft: "")
    #expect(finished.settings == session.settings)
    #expect(finished.settings.effort == "low")
  }

  @Test func draftShortcodesOverrideTheModelAndEffortOnly() throws {
    let state = ConversationPickState()
    let applied: ConversationPickState.Values = (SessionSettings(model: "opus", effort: "low", fastMode: true), models[0])
    state.begin { settings in
      settings.effort = "high"
      settings.permissionMode = .plan
      settings.fastMode = false
    }

    let sonnet = state.displayed(applied, among: models, draft: "s: Start")
    #expect(sonnet.model?.value == "sonnet")
    #expect(sonnet.settings == SessionSettings(model: "sonnet", effort: "high", permissionMode: .plan, fastMode: false))

    let haiku = state.displayed(applied, among: models, draft: "h: Start")
    #expect(haiku.model?.value == "haiku")
    #expect(haiku.settings.effort == nil)
  }

  @Test(arguments: [true, false]) func stoppedSessionSavesPicksOrReportsFailure(canSave: Bool) throws {
    let folder = URL.temporaryDirectory.appending(path: "ConversationPickStateTests-\(UUID())")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    if !canSave { try Data().write(to: folder) }

    let workspace = Workspace(recordsDirectory: folder)
    let session = Session(id: "conversation", workingDirectory: folder, updatedAt: .now)
    let state = ConversationPickState()
    var events: [String] = []

    state.change(in: session, workspace: workspace, remembers: false, { $0.effort = "high" }, apply: { _ in
      Issue.record("A stopped session cannot apply a live pick.")
    }, changed: {
      events.append(state.displayedEffort(nil) ?? "done")
    }, report: { _ in
      events.append("error")
    })

    #expect(events == (canSave ? ["high", "done"] : ["high", "error", "done"]))
    #expect(FileManager.default.fileExists(atPath: workspace.recordsURL.path) == canSave)
  }
}
