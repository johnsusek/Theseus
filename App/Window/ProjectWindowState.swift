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
  /// The sessions the window has shown, most recently on screen first, for the history bar.
  /// Ignored, because the jump bar's observer writes it while it watches the window's state.
  @ObservationIgnored var recent: [Session] = []

  /// `notes` is the project's notes folder, which the Files sidebar lists above the project.
  init(project: URL, notes: URL?, servers: WindowServers, discovery: ProjectFiles?, triggers: Triggers, pins: LinkStore) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    commands = SessionListCommands()
    guard let discovery else {
      container = nil
      return
    }

    let git = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, notes: notes, viewSettings: viewSettings, git: git, pins: pins)
    container = SidebarContainer(sessions: SessionSidebar(links: pins, commands: commands), files: files, triggers: TriggerSidebar(files: discovery, triggers: triggers, pins: pins), memories: MemorySidebar(project: project, projects: ClaudePaths.configDirectory.appending(path: "projects")), skills: SkillsSidebar(project: project), artifacts: ArtifactsSidebar(discovery: discovery, pins: pins), servers: ServerSidebar(servers: servers, pins: pins))
  }
}
