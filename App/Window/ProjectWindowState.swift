import AppKit
import TheseusCore

/// What a project keeps open in one window, whether on screen or parked.
@MainActor
final class ProjectWindowState {
  let project: URL
  let viewSettings: ProjectViewSettings
  let uncommitted: UncommittedFiles
  let container: SidebarContainer
  var history = NavigationHistory<ConversationController>()
  /// Conversations that left the forward history with unsaved Viewer edits.
  var drafts: [ConversationController] = []
  var conversations: [ConversationController] { history.unique + drafts }

  init(project: URL, servers: WindowServers) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    uncommitted = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, viewSettings: viewSettings, git: uncommitted)
    container = SidebarContainer(sessions: SessionSidebar(), files: files, triggers: TriggerSidebar(), servers: ServerSidebar(servers: servers), commands: SessionListCommands(sidebar: viewSettings))
  }

  func setParked(_ parked: Bool) {
    container.files.setParked(parked)

    if parked { uncommitted.stop() } else { uncommitted.start() }
  }
}
