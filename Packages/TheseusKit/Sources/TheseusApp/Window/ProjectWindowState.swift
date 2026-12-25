import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// What a project keeps open in its window.
@MainActor @Observable
final class ProjectWindowState {
  let project: URL
  let projectState: ProjectState
  // The sidebar's choices, which the lists and their commands read and set. Each is its own property, so a change to one leaves the
  // observers of the others alone.
  /// The keys of the lists the sidebar stacks; empty for the conversations alone.
  var sidebarLists: [String]
  /// Each stacked list's share of the stack's height, by its key.
  var sidebarHeights: [String: Double]
  var sessionStyle: SidebarStyle
  /// The conversations pull-down's sort, grouping and filter; it draws rows as the sidebar does.
  var pickerStyle: SidebarStyle
  var showsFilterBar: Bool
  var memoryOrder: MemoryOrder
  var memoryGrouping: MemoryGrouping
  var skillGrouping: SkillGrouping
  var artifactStyle: ArtifactStyle
  /// The sidebar's choices together, as the window saves them.
  var sidebar: SidebarChoices { SidebarChoices(lists: sidebarLists, listHeights: sidebarHeights, sessions: sessionStyle, picker: pickerStyle, showsFilterBar: showsFilterBar, memoryOrder: memoryOrder, memoryGrouping: memoryGrouping, skillGrouping: skillGrouping, artifactStyle: artifactStyle) }
  @ObservationIgnored private(set) lazy var commands = SessionListCommands(window: self, style: \.sessionStyle)
  @ObservationIgnored private(set) lazy var pickerCommands = SessionListCommands(window: self, style: \.pickerStyle)

  /// The pull-down's style with the sidebar's rows.
  var shownPickerStyle: SidebarStyle {
    var shown = pickerStyle
    shown.showsPrompt = sessionStyle.showsPrompt
    shown.responseLines = sessionStyle.responseLines
    return shown
  }
  @ObservationIgnored private(set) var container: SidebarContainer?
  /// The lists on screen, none while the sidebar is hidden.
  var sidebarKinds: Set<SidebarKind> = []
  /// The sessions the window has shown, most recently on screen first, for the history bar.
  /// Ignored, because the jump bar's observer writes it while it watches the window's state.
  @ObservationIgnored var recent: [Session] = []

  init(project: URL, projectStates: ProjectStates, sidebar: SidebarChoices, servers: WindowServers, discovery: ProjectFiles?, triggers: Triggers, bookmarks: BookmarkStore) {
    self.project = project
    projectState = projectStates.state(of: project)
    sidebarLists = sidebar.lists
    sidebarHeights = sidebar.listHeights
    sessionStyle = sidebar.sessions
    pickerStyle = sidebar.picker
    showsFilterBar = sidebar.showsFilterBar
    memoryOrder = sidebar.memoryOrder
    memoryGrouping = sidebar.memoryGrouping
    skillGrouping = sidebar.skillGrouping
    artifactStyle = sidebar.artifactStyle
    guard let discovery else { return }

    let git = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, discovery: discovery, projectState: projectState, git: git, bookmarks: bookmarks)
    container = SidebarContainer(window: self, sessions: SessionSidebar(bookmarks: bookmarks, commands: commands), files: files, triggers: TriggerSidebar(files: discovery, triggers: triggers, bookmarks: bookmarks), memories: MemorySidebar(project: project, projects: ClaudePaths.configDirectory.appending(path: "projects"), window: self), skills: SkillsSidebar(project: project, window: self, bookmarks: bookmarks), artifacts: ArtifactsSidebar(discovery: discovery, window: self, bookmarks: bookmarks), servers: ServerSidebar(servers: servers, bookmarks: bookmarks))
  }
}
