import AppKit
import ClaudeWorkspace
import TheseusCore

/// What a project keeps open in its window.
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
    container = SidebarContainer(sessions: SessionSidebar(), files: files, triggers: TriggerSidebar(), memories: MemorySidebar(project: project, projects: Workspace.configDirectory.appending(path: "projects")), artifacts: ArtifactsSidebar(project: project), servers: ServerSidebar(servers: servers), info: ProjectInfoSidebar(project: project), commands: commands)
  }
}
