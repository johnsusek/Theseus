import ClaudeWorkspace
import Observation
import TheseusCore

/// Status across the workspace's conversations, subagents and archived ones left out: how many need attention (waiting or
/// failed), how many wait for input, and whether any are running or finished unread.
@MainActor @Observable
final class WorkspaceStatusBadge {
  private(set) var count = 0
  private(set) var waiting = 0
  private(set) var isRunning = false
  private(set) var isDone = false
  private unowned let workspace: Workspace

  init(workspace: Workspace) {
    self.workspace = workspace
    keepCurrent(self) { $0.refresh() }
  }

  private func refresh() {
    let marks = workspace.projects.flatMap { project in
      project.sessions.filter { !$0.isArchived && $0.agent == nil }.compactMap { StatusMark($0) }
    }
    let next = marks.count { $0 == .waiting || $0 == .failed }
    let asking = marks.count { $0 == .waiting }
    let running = marks.contains(.running)
    let done = marks.contains(.unread)

    if count != next { count = next }
    if waiting != asking { waiting = asking }
    if isRunning != running { isRunning = running }
    if isDone != done { isDone = done }
  }
}
