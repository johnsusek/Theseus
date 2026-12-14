import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// What a project keeps open in its window.
@MainActor @Observable
final class ProjectWindowState {
  let project: URL
  let viewSettings: ProjectViewSettings
  let commands: SessionListCommands
  let container: SidebarContainer?
  var sidebarKind: SidebarKind?
  var history = NavigationHistory<ConversationController>()
  /// Conversations that left the forward history with unsaved Viewer edits.
  var drafts: [ConversationController] = []
  var conversations: [ConversationController] { history.unique + drafts }

  init(project: URL, servers: WindowServers, discovery: ProjectFiles?) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    commands = SessionListCommands(sidebar: viewSettings)
    guard let discovery else {
      container = nil
      return
    }

    let git = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, viewSettings: viewSettings, git: git)
    container = SidebarContainer(sessions: SessionSidebar(), files: files, triggers: TriggerSidebar(), memories: MemorySidebar(project: project, projects: Workspace.configDirectory.appending(path: "projects")), artifacts: ArtifactsSidebar(discovery: discovery), servers: ServerSidebar(servers: servers), info: ProjectInfoSidebar(project: project), commands: commands)
  }
}
