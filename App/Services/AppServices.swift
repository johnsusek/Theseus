import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusStorage
import TheseusUI
import Usage

/// The app's shared stores and runtimes, made once by the app delegate and handed at init to the windows, panes and commands that use
/// them. Most are made at first use, as they were on the delegate. `windows` reaches the project windows, which the delegate keeps.
@MainActor
final class AppServices {
  let workspace: Workspace
  /// The app delegate, which outlives everything that holds the services.
  unowned let windows: any AppWindows
  let localArtifacts = LocalArtifacts()
  let shownArtifacts = ShownArtifacts()
  let triggers = Triggers()
  let accountUsage = AccountUsage()
  /// Every project's conversations, subagents and archived ones left out, for the status menu and the Dock badge.
  private(set) lazy var workspaceAttention = AttentionSummary { [unowned self] in
    workspace.projects.flatMap(\.sessions).filter { !$0.isArchived && $0.agent == nil }
  }
  /// The sessions the project windows' sidebars list, archived ones left out, for the attention symbol they share.
  private(set) lazy var attention = AttentionSummary { [unowned self] in windows.all.flatMap(\.listedSessions).filter { !$0.isArchived } }
  private(set) lazy var previewServers = PreviewServers(records: AppPaths.support.appending(path: "servers"))
  private(set) lazy var viewerStore = ViewerStore(directory: AppPaths.support)
  private(set) lazy var linkStore = LinkStore(directory: AppPaths.support)
  private(set) lazy var attachedPaths = AttachedPaths(directory: AppPaths.support)
  private(set) lazy var extensionLoader = ArtifactRuntime(services: self)
  private(set) lazy var artifactScheme = ArtifactSchemeHandler(loader: extensionLoader)
  private(set) lazy var appHost = AppHost(loader: extensionLoader)
  private(set) lazy var appInstaller = AppInstaller(runtime: extensionLoader) { [unowned self] in windows.all }
  private(set) lazy var search = Search(services: self)
  private(set) lazy var appPanels = AppPanels(services: self)
  private(set) lazy var appSessions = AppSessions(services: self)
  private(set) lazy var appHistory = AppHistory(services: self)
  private(set) lazy var appTriggers = AppTriggers(services: self)
  private var projectFiles: [String: ProjectFiles] = [:]

  init(workspace: Workspace, windows: any AppWindows) {
    self.workspace = workspace
    self.windows = windows
  }

  func files(in project: URL) -> ProjectFiles {
    let project = project.standardizedFileURL

    if let found = projectFiles[project.path] { return found }

    let files = ProjectFiles(project: project, notes: workspace.notes)
    projectFiles[project.path] = files
    keepCurrent(files) { [unowned self] files in triggers.announceNew(in: files) }
    return files
  }

  /// Follows the files of the projects with a window open and of the apps that run, whose trigger files their File > Triggers lists.
  func watchProjectFiles() {
    let open = Set((windows.openProjects + appHost.connectedFolders).map { $0.standardizedFileURL.path })

    for (path, files) in projectFiles { files.setWatched(open.contains(path)) }
  }

  /// Drops the file lists of projects that are neither in the workspace nor open in a window.
  func pruneProjectFiles() {
    let paths = workspace.projects.map(\.path) + windows.openProjects
    let live = Set(paths.map { $0.standardizedFileURL.path })
    projectFiles = projectFiles.filter { live.contains($0.key) }
  }

  func markRead(_ session: Session) throws {
    guard session.isUnread else { return }

    SidebarSettings.shared.readInView.insert(session.id)
    try workspace.markRead(session)
  }
}
