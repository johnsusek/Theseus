import AppKit

/// Fills the Extensions menu from the front project window: a section headed by each extension's name in its scope, holding its
/// Approve or Turn On item when it needs one. The items go up the responder chain to the project window.
@MainActor
final class ExtensionsMenuDelegate: NSObject, NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    // With a sheet open the key window is its own, and the project window is the main one.
    let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)
    let window = (front.isEmpty ? NSApp.orderedWindows : front).lazy.compactMap { $0.windowController as? ProjectWindowController }.first { !$0.isQuick }

    guard let window, case let entries = window.app.extensionLoader.entries(in: [window.project]), !entries.isEmpty else {
      let none = NSMenuItem(title: String(localized: .extensionNone), action: nil, keyEquivalent: "")
      none.isEnabled = false
      menu.items = [none]
      return
    }

    menu.items = entries.flatMap { entry in [.sectionHeader(title: entry.name)] + items(for: entry) }
  }

  private func items(for entry: ExtensionEntry) -> [NSMenuItem] {
    switch entry.state {
    case .needsApproval:
      return [item(.extensionApproveCommand, #selector(ProjectWindowController.approveExtension(_:)), entry)]
    case .off, .crashed:
      return [item(.extensionTurnOn, #selector(ProjectWindowController.turnOnExtension(_:)), entry)]
    case .buildFailed:
      let failed = NSMenuItem(title: entry.state.title, action: nil, keyEquivalent: "")
      failed.isEnabled = false
      return [failed]
    case .building, .running:
      return []
    }
  }

  private func item(_ title: LocalizedStringResource, _ action: Selector, _ entry: ExtensionEntry) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
    item.representedObject = entry.folder
    return item
  }
}

extension ProjectWindowController {
  @objc func approveExtension(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL, let window else { return }

    Task {
      do {
        _ = try await app.extensionLoader.askToApprove(folder, on: window)
      } catch {
        showError(error, as: "Extension Approval Failed", on: window)
      }
    }
  }

  @objc func turnOnExtension(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    app.extensionLoader.setEnabled(true, folder)
  }
}
