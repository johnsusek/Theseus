import AppKit
import TheseusCore

/// Keep as App, Undo Send, Allow Claude, Show Source and Remove for a native artifact: the one a menu item names by its tab id or
/// folder, or for the menu bar, the one the sidebar shows or the Viewer has selected. Menu bar items reach a conversation's commands
/// through its window, beside its Viewer; the menus of a tab, a page and the Artifacts list target them.
@MainActor
final class ArtifactCommands: NSObject, NSMenuItemValidation {
  private unowned let viewer: Viewer

  init(viewer: Viewer) { self.viewer = viewer }

  /// The commands that apply to the artifact in `folder`, shown on the tab `tabId` when they come from one.
  func menuItems(folder: URL, tabId: String? = nil) -> [NSMenuItem] {
    let actions: [(LocalizedStringResource, Selector)] = [
      (.appKeepMenu, #selector(keepAsApp(_:))),
      (.artifactMenuUndoSend, #selector(undoSend(_:))),
      (.artifactVouchAllow, #selector(vouchForApp(_:))),
      (.artifactMenuShowSource, #selector(showAppSource(_:))),
      (.artifactMenuRemove, #selector(removeApp(_:)))
    ]

    return actions.compactMap { title, action in
      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = (tabId as Any?) ?? folder
      return validateMenuItem(item) ? item : nil
    }
  }

  private func folder(_ sender: Any?) -> URL? {
    let represented = (sender as? NSMenuItem)?.representedObject

    if let folder = represented as? URL { return folder }
    if let id = represented as? String { return viewer.item(id).flatMap(viewer.appFolder) }

    let host = viewer.conversation.host

    if let sidebar = host.split.container {
      switch sidebar.visibleKind {
      case .artifacts:
        if let folder = sidebar.artifacts.selectedFolder { return folder }
      case .extensionList(let address):
        return host.app.extensionLoader.folder(for: address)
      default: break
      }
    }

    return viewer.isVisible ? viewer.selected.flatMap(viewer.appFolder) : nil
  }

  /// The folder Keep as App would keep: the artifact of the tab the menu opened on, or of the tab selected for the menu bar.
  private func keepFolder(_ sender: Any?) -> URL? {
    let represented = (sender as? NSMenuItem)?.representedObject

    if let folder = represented as? URL { return folder }
    if let id = represented as? String { return viewer.item(id).flatMap(viewer.appFolder) }

    return viewer.isVisible ? viewer.selected.flatMap(viewer.appFolder) : nil
  }

  private func canKeepAsApp(_ folder: URL) -> Bool {
    let host = viewer.conversation.host

    return KeepAsApp.isOffered(folder, project: host.project, isVouched: host.app.extensionLoader.trust.isVouched(folder))
  }

  @objc func keepAsApp(_ sender: Any?) {
    guard let folder = keepFolder(sender), canKeepAsApp(folder) else { return }

    let app = viewer.conversation.host.app
    let window = viewer.conversation.window

    Task {
      do {
        try await app.keepAsApp(folder)
      } catch {
        showError(error, as: String(localized: .appKeepFailed), on: window)
      }
    }
  }

  /// Puts back the data the agent's last `send_to_app` replaced.
  @objc func undoSend(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    let conversation = viewer.conversation

    Task {
      do {
        try await conversation.host.app.extensionLoader.changes.undoSend(folder)
      } catch {
        showError(error, as: String(localized: .appSendUndoFailed), on: conversation.window)
      }
    }
  }

  /// Vouches again for an artifact whose sources changed outside Claude, so Claude can read and control it.
  @objc func vouchForApp(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    viewer.conversation.host.app.extensionLoader.trust.vouch(for: folder, window: viewer.conversation.window)
  }

  private func linkedApp(_ folder: URL) -> AppSource? {
    do {
      return try AppSource.read(appFolder: folder)
    } catch {
      log.error("Source of \(folder.path, privacy: .public) unreadable: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Opens the app's folder on GitHub at the commit it came from.
  @objc func showAppSource(_ sender: Any?) {
    guard let source = folder(sender).flatMap(linkedApp), let link = URL(string: source.address).flatMap(AppLink.init) else { return }

    let tree = link.path.isEmpty ? "" : "/" + link.path
    viewer.conversation.showInViewer(.page("https://github.com/\(link.owner)/\(link.repo)/tree/\(source.commit)\(tree)"))
  }

  @objc func removeApp(_ sender: Any?) {
    guard let folder = folder(sender), linkedApp(folder) != nil else { return }

    let app = viewer.conversation.host.app

    do {
      try app.appInstaller.removeLinkedApp(folder)

      let artifact = LocalArtifact.id(for: folder)
      let conversations = app.conversations
      let windows = Set(app.windows + conversations.map(\.host))

      for conversation in conversations { conversation.viewer.closeArtifact(artifact) }
      for window in windows { window.split.container?.removeArtifact(artifact) }
    } catch {
      showError(error, as: String(localized: .appLinkFailed), on: viewer.conversation.window)
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let loader = viewer.conversation.host.app.extensionLoader

    switch menuItem.action {
    case #selector(keepAsApp(_:)):
      return keepFolder(menuItem).map(canKeepAsApp) == true
    case #selector(undoSend(_:)):
      return folder(menuItem).map(loader.changes.canUndoSend) == true
    case #selector(vouchForApp(_:)):
      return folder(menuItem).map { loader.trust.approval(of: $0) == .on && loader.trust.vouchIsStale($0) } == true
    case #selector(showAppSource(_:)), #selector(removeApp(_:)):
      return folder(menuItem).flatMap(linkedApp) != nil
    default:
      return true
    }
  }
}
