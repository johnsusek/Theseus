import ClaudeWorkspace
import Observation
import TheseusCore

@MainActor @Observable
final class WorkspaceStatusBadge {
  struct Summary: Equatable {
    var count = 0
    var highest: StatusMark?
  }

  private(set) var summary = Summary()
  private unowned let workspace: Workspace

  init(workspace: Workspace) {
    self.workspace = workspace
    keepCurrent(self) { $0.refresh() }
  }

  private func refresh() {
    var next = Summary()

    for project in workspace.projects {
      for session in project.sessions where !session.isArchived && session.agent == nil {
        guard let mark = StatusMark(session) else { continue }

        next.count += 1

        if mark.rawValue < next.highest?.rawValue ?? StatusMark.allCases.count { next.highest = mark }
      }
    }

    if summary != next { summary = next }
  }
}
