import AppKit
import TheseusCore

/// Window > Move to Window: New Window, then every other window that can take a project, named by the projects it holds. The items
/// go up the responder chain to the window in front.
final class MoveToWindowMenu: NSObject, NSMenuDelegate {
  unowned let app: AppDelegate

  init(app: AppDelegate) {
    self.app = app
    super.init()
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    let front = NSApp.mainWindow?.windowController as? ProjectWindowController
    let others = app.windows.filter { $0 !== front && !$0.isLoneScratch }
    let scratch = app.workspace.scratchDirectory
    let newWindow = NSMenuItem(title: String(localized: .menuFileNewWindow), action: #selector(ProjectWindowController.moveToNewWindow(_:)), keyEquivalent: "")
    let windows = others.map { other in
      let item = NSMenuItem(title: other.projects.all.map { projectTitle($0.project, scratch: scratch) }.joined(separator: ", "), action: #selector(ProjectWindowController.moveToWindow(_:)), keyEquivalent: "")
      item.representedObject = other
      return item
    }

    menu.items = [newWindow] + (windows.isEmpty ? [] : [.separator()] + windows)
  }
}
