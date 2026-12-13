import AppKit
import ClaudeWorkspace
import TheseusCore

/// What a project keeps open in one window, whether on screen or parked.
@MainActor
final class ProjectWindowState {
  let project: URL
  let viewSettings: ProjectViewSettings
  let commands: SessionListCommands
  let container: SidebarContainer?
  var history = NavigationHistory<ConversationController>()
  /// Conversations that left the forward history with unsaved Viewer edits.
  var drafts: [ConversationController] = []
  var conversations: [ConversationController] { history.unique + drafts }

  init(project: URL, servers: WindowServers, hasSidebar: Bool) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    commands = SessionListCommands(sidebar: viewSettings)
    guard hasSidebar else {
      container = nil
      return
    }

    let git = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, viewSettings: viewSettings, git: git)
    container = SidebarContainer(sessions: SessionSidebar(), files: files, triggers: TriggerSidebar(), memories: MemorySidebar(project: project, projects: Workspace.configDirectory.appending(path: "projects")), servers: ServerSidebar(servers: servers), commands: commands)
  }

  func setParked(_ parked: Bool) {
    guard let files = container?.files else { return }

    files.setParked(parked)

    if parked { files.git.stop() } else { files.git.start() }
  }
}
