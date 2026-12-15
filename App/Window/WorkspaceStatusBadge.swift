import ClaudeWorkspace
import Observation
import TheseusCore

/// How many conversations across the workspace show a status mark, subagents and archived ones left out.
@MainActor @Observable
final class WorkspaceStatusBadge {
  private(set) var count = 0
  private unowned let workspace: Workspace

  init(workspace: Workspace) {
    self.workspace = workspace
    keepCurrent(self) { $0.refresh() }
  }

  private func refresh() {
    let next = workspace.projects.reduce(0) { total, project in
      total + project.sessions.filter { !$0.isArchived && $0.agent == nil && StatusMark($0) != nil }.count
    }

    if count != next { count = next }
  }
}
