import AppKit
import TheseusCore
import TheseusUI

/// Undo Send and Allow Claude for an applet: the one a menu item names by its tab id or folder, or for the menu bar, the one the
/// sidebar shows or the Viewer has selected. Menu bar items reach a conversation's commands through its window, beside its Viewer;
/// the menus of a tab, a page and the Library list target them.
@MainActor
final class LibraryCommands: NSObject, NSMenuItemValidation {
  private unowned let viewer: Viewer
  private let services: AppServices

  init(viewer: Viewer, services: AppServices) {
    self.viewer = viewer
    self.services = services
  }

  /// The commands that apply to the library item in `folder`, shown on the tab `tabId` when they come from one.
  func menuItems(folder: URL, tabId: String? = nil) -> [NSMenuItem] {
    let actions: [(LocalizedStringResource, Selector)] = [(.appletMenuUndoSend, #selector(undoSend(_:))), (.appletVouchAllow, #selector(vouchForApplet(_:))), (.appletMenuLive, #selector(liveRebuild(_:)))]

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

    // The Library list in a window of its own stays on screen, so it counts only while it has the keyboard.
    if let sidebar = viewer.projectWindow.split.container, (sidebar.isShown && sidebar.kind == .library) || sidebar.pane(.library).holdsKeyboard, let folder = sidebar.library.selectedFolder { return folder }

    return viewer.isVisible ? viewer.selected.flatMap(viewer.appletFolder) : nil
  }

  /// Puts back the data the agent's last `send_to_applet` replaced.
  @objc func undoSend(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    let window = viewer.window

    Task {
      do {
        try await services.applets.changes.undoSend(folder)
      } catch {
        showError(error, as: String(localized: .appletSendUndoFailed), on: window)
      }
    }
  }

  /// Vouches again for a library item whose sources changed outside Claude, so Claude can read and control it.
  @objc func vouchForApplet(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    services.applets.trust.vouch(for: folder, window: viewer.window)
  }

  @objc func liveRebuild(_ sender: Any?) {
    guard let folder = folder(sender) else { return }

    let trust = services.applets.trust
    trust.setLive(!trust.isLive(folder), for: folder)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let runtime = services.applets

    switch menuItem.action {
    case #selector(undoSend(_:)):
      return folder(menuItem).map(runtime.changes.canUndoSend) == true
    case #selector(liveRebuild(_:)):
      guard let folder = folder(menuItem), let loaded = runtime.loadedApplet(at: folder.path), loaded.pages > 0 else { return false }

      menuItem.state = runtime.trust.isLive(folder) ? .on : .off
      return runtime.trust.mayServe(folder)
    case #selector(vouchForApplet(_:)):
      return folder(menuItem).map { runtime.trust.mayServe($0) && runtime.trust.vouchIsStale($0) } == true
    default:
      return true
    }
  }
}
