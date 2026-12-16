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

  init(project: URL, servers: WindowServers, discovery: ProjectFiles?, pins: LinkStore) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    commands = SessionListCommands()
    guard let discovery else {
      container = nil
      return
    }

    let git = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, viewSettings: viewSettings, git: git, pins: pins)
    container = SidebarContainer(sessions: SessionSidebar(), files: files, triggers: TriggerSidebar(project: project, pins: pins), memories: MemorySidebar(project: project, projects: Workspace.configDirectory.appending(path: "projects")), artifacts: ArtifactsSidebar(discovery: discovery, pins: pins), servers: ServerSidebar(servers: servers, pins: pins), info: ProjectInfoSidebar(project: project), commands: commands)
  }
}
