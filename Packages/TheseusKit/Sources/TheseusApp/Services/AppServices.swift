import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusStorage
import TheseusUI
import Usage

/// The app's shared stores and runtimes, made once by the app delegate and handed at init to the windows, panes and commands that use
/// them. Most are made at first use, as they were on the delegate.
@MainActor
public final class AppServices {
  let workspace: Workspace
  /// The model servers, which the workspace launches custom-model conversations on.
  let modelServers: ModelServerCatalog
  public private(set) lazy var windows = WindowRegistry(services: self)
  let localArtifacts = LocalArtifacts()
  let shownArtifacts = ShownArtifacts()
  public let triggers = Triggers()
  public let accountUsage = AccountUsage()
  /// Every project's conversations, subagents and archived ones left out, for the status menu and the Dock badge.
  public private(set) lazy var workspaceAttention = AttentionSummary { [unowned self] in
    workspace.projects.flatMap(\.sessions).filter { !$0.isArchived && $0.agent == nil }
  }
  /// The sessions the project windows' sidebars list, archived ones left out, for the attention symbol they share.
  private(set) lazy var attention = AttentionSummary { [unowned self] in windows.all.flatMap(\.listedSessions).filter { !$0.isArchived } }
  public private(set) lazy var previewServers = PreviewServers(records: AppPaths.support.appending(path: "servers"))
  /// Made with the services, so the workspace forgets a session's tabs, draft and attached paths from its first reload.
  public let sessionStores: SessionStores
  private(set) lazy var bookmarkStore = BookmarkStore(directory: AppPaths.support)
  public private(set) lazy var projectStates = ProjectStates(directory: AppPaths.support)
  public private(set) lazy var artifacts = ArtifactRuntime(services: self)
  private(set) lazy var artifactScheme = ArtifactSchemeHandler(runtime: artifacts)
  public private(set) lazy var appHost = AppHost(runtime: artifacts)
  public private(set) lazy var appInstaller = AppInstaller(runtime: artifacts) { [unowned self] in windows.all }
  public private(set) lazy var search = Search(services: self)
  private(set) lazy var appPanels = AppPanels(services: self)
  public private(set) lazy var appSessions = AppSessions(services: self)
  private(set) lazy var appHistory = AppHistory(services: self)
  private(set) lazy var appTriggers = AppTriggers(services: self)
  private var projectFiles: [String: ProjectFiles] = [:]

  /// `modelServers` is the catalog `workspace` was made with.
  public init(workspace: Workspace, modelServers: ModelServerCatalog) {
    self.workspace = workspace
    self.modelServers = modelServers
    sessionStores = SessionStores(directory: AppPaths.support, workspace: workspace)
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
  public func pruneProjectFiles() {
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
