import AppKit
import TheseusCore
import TheseusUI

/// Add to Dock, Undo Send, Allow Claude, Show Source and Remove for an applet: the one a menu item names by its tab id or
/// folder, or for the menu bar, the one the sidebar shows or the Viewer has selected. Menu bar items reach a conversation's commands
/// through its window, beside its Viewer; the menus of a tab, a page and the Artifacts list target them.
@MainActor
final class ArtifactCommands: NSObject, NSMenuItemValidation {
  private unowned let viewer: Viewer
  private let services: AppServices

  init(viewer: Viewer, services: AppServices) {
    self.viewer = viewer
    self.services = services
  }

  /// The commands that apply to the artifact in `folder`, shown on the tab `tabId` when they come from one.
  func menuItems(folder: URL, tabId: String? = nil) -> [NSMenuItem] {
    let actions: [(LocalizedStringResource, Selector)] = [
      (.appletDockMenu, #selector(addToDock(_:))),
      (.appletMenuUndoSend, #selector(undoSend(_:))),
      (.appletVouchAllow, #selector(vouchForApplet(_:))),
      (.appletMenuShowSource, #selector(showAppletSource(_:))),
      (.appletMenuRemove, #selector(removeApplet(_:)))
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
    if let id = represented as? String { return viewer.item(id).flatMap(viewer.appletFolder) }

    let host = viewer.conversation.projectWindow

    if let sidebar = host.split.container {
      switch sidebar.visibleKind {
      case .artifacts:
        if let folder = sidebar.artifacts.selectedFolder { return folder }
      case .appletList(let address):
        return services.applets.folder(for: address)
      default: break
      }
    }

    return viewer.isVisible ? viewer.selected.flatMap(viewer.appletFolder) : nil
  }

  /// The folder Add to Dock would move: the applet of the tab the menu opened on, or of the tab selected for the menu bar.
  private func folderToDock(_ sender: Any?) -> URL? {
    let represented = (sender as? NSMenuItem)?.representedObject

    if let folder = represented as? URL { return folder }
    if let id = represented as? String { return viewer.item(id).flatMap(viewer.appletFolder) }

    return viewer.isVisible ? viewer.selected.flatMap(viewer.appletFolder) : nil
  }

  private func canAddToDock(_ folder: URL) -> Bool {
    AddToDock.isOffered(folder, project: viewer.conversation.projectWindow.project, isVouched: services.applets.trust.isVouched(folder))
  }

  @objc func addToDock(_ sender: Any?) {
    guard let folder = folderToDock(sender), canAddToDock(folder) else { return }

    let window = viewer.conversation.window

    Task {
      do {
        try await services.addToDock(folder)
      } catch {
        showError(error, as: String(localized: .appletDockFailed), on: window)
      }
    }
  }

  /// Puts back the data the agent's last `send_to_applet` replaced.
  @objc func undoSend(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    let conversation = viewer.conversation

    Task {
      do {
        try await services.applets.changes.undoSend(folder)
      } catch {
        showError(error, as: String(localized: .appletSendUndoFailed), on: conversation.window)
      }
    }
  }

  /// Vouches again for an artifact whose sources changed outside Claude, so Claude can read and control it.
  @objc func vouchForApplet(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    services.applets.trust.vouch(for: folder, window: viewer.conversation.window)
  }

  private func linkedApplet(_ folder: URL) -> AppletSource? {
    do {
      return try AppletSource.read(appletFolder: folder)
    } catch {
      log.error("Source of \(folder.path, privacy: .public) unreadable: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Opens the applet's folder on GitHub at the commit it came from.
  @objc func showAppletSource(_ sender: Any?) {
    guard let source = folder(sender).flatMap(linkedApplet), let link = URL(string: source.address).flatMap(AppletLink.init) else { return }

    let tree = link.path.isEmpty ? "" : "/" + link.path
    viewer.conversation.showInViewer(.page("https://github.com/\(link.owner)/\(link.repo)/tree/\(source.commit)\(tree)"))
  }

  @objc func removeApplet(_ sender: Any?) {
    guard let folder = folder(sender), linkedApplet(folder) != nil else { return }

    do {
      try services.appletInstaller.removeLinkedApplet(folder)

      let applet = LocalArtifact.id(for: folder)

      for conversation in services.windows.conversations { conversation.viewer.closeApplet(applet) }
      for window in Set(services.windows.all + services.windows.conversations.map(\.projectWindow)) { window.split.container?.removeApplet(applet) }
    } catch {
      showError(error, as: String(localized: .appletLinkFailed), on: viewer.conversation.window)
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let runtime = services.applets

    switch menuItem.action {
    case #selector(addToDock(_:)):
      return folderToDock(menuItem).map(canAddToDock) == true
    case #selector(undoSend(_:)):
      return folder(menuItem).map(runtime.changes.canUndoSend) == true
    case #selector(vouchForApplet(_:)):
      return folder(menuItem).map { runtime.trust.mayServe($0) && runtime.trust.vouchIsStale($0) } == true
    case #selector(showAppletSource(_:)), #selector(removeApplet(_:)):
      return folder(menuItem).flatMap(linkedApplet) != nil
    default:
      return true
    }
  }
}
