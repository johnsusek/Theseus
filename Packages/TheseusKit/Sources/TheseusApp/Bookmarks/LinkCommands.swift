import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

extension ItemLink {
  /// A conversation's link, in the project its sidebar lists it under.
  @MainActor static func conversation(_ session: Session) -> ItemLink {
    ItemLink(.conversation, project: (session.agentRoot ?? session).project?.path ?? session.workingDirectory, key: session.id, title: session.rowTitle)
  }

  /// The symbol a bookmark shows where a file has no icon of its own.
  var symbol: String {
    switch kind {
    case .conversation: SidebarKind.sessions.symbol
    case .file: "doc"
    case .artifact: SidebarKind.artifacts.symbol
    case .trigger: SidebarKind.triggers.symbol
    case .page: "globe"
    case .server, .task, .tab: SidebarKind.run.symbol
    case .command: SidebarKind.skills.symbol
    }
  }
}

extension AppServices {
  /// Opens a bookmark: a page in the front project window's Viewer, anything else in its own project's window. A missing target asks
  /// whether to remove the bookmark and opens nothing.
  func open(_ link: ItemLink, path: String?) {
    guard !isMissing(link, path: path) else { return askToRemove(link) }

    let front = ProjectWindowController.frontProject

    if link.kind == .page, let front {
      front.window?.makeKeyAndOrderFront(nil)
      return front.open(link)
    }

    windows.showProject(at: URL(filePath: link.project), preferring: front).open(link)
  }

  /// A bookmark's name: a conversation's title now, a file's or trigger's name where it is now (`path`), else the name it was saved with.
  func title(of link: ItemLink, path: String?) -> String {
    switch link.kind {
    case .conversation: workspace.session(link.key)?.rowTitle ?? link.title
    case .file, .trigger: path.map { URL(filePath: $0).lastPathComponent } ?? link.title
    default: link.title
    }
  }

  /// Whether a bookmark's thing is gone: its project folder, its conversation, its file, its name in launch.json or tasks.json, or a
  /// command the project's saved skills snapshot lacks. With no snapshot saved, a command is not missing. `path` is where a file-backed
  /// link's thing is now, nil when it is missing.
  func isMissing(_ link: ItemLink, path: String?) -> Bool {
    guard link.kind != .page else { return false }

    guard FileManager.default.fileExists(atPath: link.project) else { return true }

    let project = URL(filePath: link.project)

    do {
      switch link.kind {
      case .conversation: return workspace.session(link.key) == nil
      case .file, .artifact, .trigger: return path == nil
      case .server: return try !LaunchFiles(project).configurations().contains { $0.name == link.key }
      case .task: return try !LaunchFiles(project).tasks().contains { $0.name == link.key }
      case .page, .tab: return false
      case .command: return SkillSnapshot.load(for: project).map { snapshot in !snapshot.commands.contains { $0.name == link.key } } ?? false
      }
    } catch {
      log.debug("Bookmark \(link.id, privacy: .public) is missing: \(error.localizedDescription, privacy: .public)")
      return true
    }
  }

  private func askToRemove(_ link: ItemLink) {
    let alert = NSAlert()
    alert.messageText = String(localized: .bookmarkMissing(name: link.title))
    alert.addButton(withTitle: String(localized: .bookmarkRemove))
    alert.addButton(withTitle: String(localized: .commonCancel))
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    do {
      try bookmarkStore.removeBookmark(link)
    } catch {
      showError(error, as: String(localized: .bookmarkFailed), on: nil)
    }
  }
}

extension ProjectWindowController {
  /// Opens a pin or bookmark in this window: a conversation, a file in the Viewer, a folder in the Files list, an artifact's page, a
  /// server or task as its Run row's double click does, a trigger in the Triggers list, a command in the Skills list, and a page in the
  /// Viewer. A pinned tab's link lives only in the Viewer's strip.
  func open(_ link: ItemLink) {
    let url = URL(filePath: link.key)

    switch link.kind {
    case .conversation:
      if let session = services.workspace.session(link.key) { services.windows.showConversation(session, in: self) }
    case .file:
      var isFolder: ObjCBool = false

      if FileManager.default.fileExists(atPath: link.key, isDirectory: &isFolder), isFolder.boolValue { return revealInSidebar(url) }

      current?.showInViewer(.file(url))
    case .artifact: showArtifact(url)
    case .server: servers.activate(.server(link.key))
    case .task: servers.activate(.task(link.key))
    case .trigger: revealTrigger(link.key)
    case .page: current?.showInViewer(.page(link.key))
    case .tab: break
    case .command:
      split.showSidebar(.skills)
      split.container?.skills.reveal(link.key)
    }
  }
}
