import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore

extension ProjectWindowController: ConversationHost, PlanUsageActions {
  package var workspace: Workspace { services.workspace }
  package var drafts: Drafts { services.sessionStores.drafts }
  package var attachedPaths: AttachedPaths { services.sessionStores.attachedPaths }
  package var modelServers: ModelServerCatalog { services.modelServers }
  package var historySessions: [Session] { services.workspace.projects.flatMap(\.sessions) }
  package var folderMenuItems: [NSMenuItem]? { sessionCommands.folderMenuItems(nil) }

  package func transcriptLevel(in folder: URL) -> TranscriptLevel { services.projectStates.state(of: folder).transcriptLevel }

  /// A conversation picked in the history or a link shows wherever it is open; a fork or a subagent opens here.
  package func showConversation(_ session: Session, here: Bool) {
    if here { return services.windows.showConversation(session, in: self) }

    services.windows.showConversation(session)
  }

  package func open(_ target: ViewerTarget, for conversation: ConversationController) { conversation.showInViewer(target) }

  package func confirmTrust(_ folder: URL) async throws { try await ProjectTrust.confirm(folder, in: window) }

  package func markRead(_ session: Session) throws { try services.markRead(session) }

  package func makeViewer(for conversation: ConversationController) -> (any ConversationViewer)? { Viewer(conversation: conversation, services: services) }

  package func fileItems(for transcript: TranscriptView, of conversation: ConversationController) -> ((URL) -> [NSMenuItem])? {
    let actions = FileActions(transcript: transcript)
    actions.window = { [unowned conversation] in conversation.window }
    conversation.connectSidebar(to: actions)
    return actions.transcriptItems
  }

  package var runCommand: ((_ command: String, _ folder: URL, _ finished: @escaping (_ output: String, _ status: Int32?) -> Void) -> Void)? {
    { command, folder, finished in self.runInTerminal(command, in: folder, onFinish: finished) }
  }

  package var showShell: ((_ toolUseId: String) -> Void)? { { toolUseId in self.panel.showShell(toolUseId: toolUseId) } }

  /// An applet's session reads only the applet's folder, so its panel copies attached files there.
  package var importAttachment: ((_ url: URL, _ folder: URL) async throws -> ControlAttachment)? {
    guard case .appletPanel = style else { return nil }

    return { [services] url, folder in try await services.appletProcesses.importAttachment(at: url, into: folder) }
  }

  /// An applet's panel puts the applet's files back as they were before the rewound turn.
  package var restoreFolder: ((_ prompts: [String]) async throws -> Void)? {
    guard case .appletPanel = style else { return nil }

    return { [services, project] prompts in try await services.appletProcesses.restore(project, before: prompts) }
  }

  /// In the panel of an applet with no Swift files yet, the question that starts it.
  package var blankPlaceholder: String? {
    guard case .appletPanel = style, AppletSources.files(in: project).isEmpty else { return nil }

    return String(localized: .appletPanelPlaceholder)
  }

  /// An applet's conversations run in a mode the applet fixes.
  package var picksMode: Bool {
    guard case .appletPanel = style else { return true }

    return false
  }

  /// Lists what `conversation` did in the Activity panel, while the panel shows and it is the conversation on screen.
  package func feedActivity(from conversation: ConversationController) {
    guard showsActivity, current === conversation else { return }

    activity.list(conversation)
    guard let input = conversation.activityInput else { return }

    activity.show(input, projectName: project.lastPathComponent)
  }

  package func restorableSessionChanged() { services.windows.saveWindows() }
}

extension ConversationController {
  /// Every conversation in Theseus shows in a project window, the quick conversation or an applet's panel.
  var projectWindow: ProjectWindowController { host as! ProjectWindowController }
  var services: AppServices { projectWindow.services }
  /// A project window makes a Viewer for each of its conversations.
  var viewer: Viewer { viewerPane as! Viewer }

  /// Shows a page or a file in the conversation's Viewer. The transcript's cards, `show_file`, the file browser and the Servers menu
  /// all come through here. A `preview` file takes the Viewer's preview tab.
  func showInViewer(_ target: ViewerTarget, preview: Bool = false) { viewer.show(target, preview: preview) }

  /// Loads an applet and shows its first Viewer tab, or else its first sidebar list, returning the newest build's errors.
  @discardableResult
  func showApplet(_ folder: URL) async throws -> (loaded: LoadedApplet, errors: [CompilerDiagnostic]) {
    let runtime = services.applets

    // Showing an artifact again after an edit restarts one that crashed.
    if runtime.trust.approval(of: folder) == .crashed { runtime.trust.setEnabled(true, folder, window: projectWindow.window) }

    let loaded = runtime.load(folder)

    // The first tab shows the build's progress; an artifact with no tab closes it once it loads.
    if loaded.contents?.tabs.isEmpty != true { viewer.show(runtime.address(of: loaded.folder, mount: ""), title: loaded.name) }

    return try await runtime.withSettled(loaded) { errors in
      guard let contents = loaded.contents else { throw ToolFailure("The applet did not load.") }

      if contents.tabs.isEmpty, let first = contents.lists.first { projectWindow.split.showSidebar(.appletList(runtime.address(of: loaded.folder, list: first.id))) }

      return (loaded, errors)
    }
  }

  func connectSidebar(to actions: FileActions) {
    actions.revealInSidebar = { [unowned self] url in projectWindow.revealInSidebar(url) }
    actions.sidebarHolds = { [unowned self] url in projectWindow.files?.holds(url) == true }
    actions.pinProject = projectWindow.project
    actions.pinTarget = projectWindow.sessionCommands
  }
}

extension Viewer: ConversationViewer {
  func follow(_ session: Session, isBusy: Bool) { follower.follow(session, isBusy: isBusy) }

  var responders: [AnyObject] { [self, artifactCommands] }
}
