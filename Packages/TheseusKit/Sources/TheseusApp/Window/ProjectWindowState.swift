import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// What a project keeps open in its window.
@MainActor @Observable
final class ProjectWindowState {
  let project: URL
  /// The project was made by name alone, so the window leaves out what belongs to a folder of code: Run and the changed files.
  let isFolderless: Bool
  let projectState: ProjectState
  // The sidebar's choices, which the lists and their commands read and set. Each is its own property, so a change to one leaves the
  // observers of the others alone.
  /// The picked list's key; nil for the conversations.
  var sidebarList: String?
  var sessionStyle: SidebarStyle
  /// The conversations pull-down's sort, grouping and filter; it draws rows as the sidebar does.
  var pickerStyle: SidebarStyle
  var showsFilterBar: Bool
  var libraryStyle: LibraryStyle
  /// The sidebar's choices together, as the window saves them.
  var sidebar: SidebarChoices { SidebarChoices(list: sidebarList, sessions: sessionStyle, picker: pickerStyle, showsFilterBar: showsFilterBar, libraryStyle: libraryStyle) }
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
  /// The lists on screen, in the sidebar and in windows of their own.
  var shownLists: Set<SidebarKind> = []
  /// The sessions the window has shown, most recently on screen first, for the history bar.
  /// Ignored, because the jump bar's observer writes it while it watches the window's state.
  @ObservationIgnored var recent: [Session] = []

  init(project: URL, projectStates: ProjectStates, sidebar: SidebarChoices, servers: WindowServers, discovery: ProjectFiles?, triggers: Triggers, bookmarks: BookmarkStore) {
    self.project = project
    isFolderless = TheseusCore.isFolderless(project)
    projectState = projectStates.state(of: project)
    sidebarList = sidebar.list
    sessionStyle = sidebar.sessions
    pickerStyle = sidebar.picker
    showsFilterBar = sidebar.showsFilterBar
    libraryStyle = sidebar.libraryStyle
    guard let discovery else { return }

    let git = UncommittedFiles(root: project)
    let files = FileSidebar(root: project, discovery: discovery, projectState: projectState, git: git, bookmarks: bookmarks)
    container = SidebarContainer(window: self, sessions: SessionSidebar(bookmarks: bookmarks, commands: commands), files: files, triggers: TriggerSidebar(files: discovery, triggers: triggers, bookmarks: bookmarks), library: LibrarySidebar(discovery: discovery, window: self, bookmarks: bookmarks), servers: ServerSidebar(servers: servers, bookmarks: bookmarks))
  }
}
