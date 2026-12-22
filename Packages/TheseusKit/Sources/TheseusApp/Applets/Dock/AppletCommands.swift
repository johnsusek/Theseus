import AppKit
import TheseusUI

/// File > New Theseus Applet… and File > Open Theseus Applet.
extension AppServices {
  /// Asks for a name, makes the applet and opens it.
  public func newTheseusApplet() {
    let alert = NSAlert()
    let field = NSTextField(string: "")

    field.placeholderString = String(localized: .appletNewName)
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
    alert.messageText = String(localized: .appletNewTitle)
    alert.accessoryView = field
    alert.addButton(withTitle: String(localized: .appletNewCreate))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.window.initialFirstResponder = field

    let create = { [unowned self] (response: NSApplication.ModalResponse) in
      let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard response == .alertFirstButtonReturn, !name.isEmpty else { return }

      Task {
        do {
          try await appletProcesses.make(named: name)
        } catch {
          presentAppletError(error, as: String(localized: .appletNewFailed))
        }
      }
    }

    guard let window = NSApp.keyWindow else { return create(alert.runModal()) }

    alert.beginSheetModal(for: window, completionHandler: create)
  }

  /// Opens the applet an Open Theseus Applet item holds.
  public func openApplet(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    Task {
      do {
        try await appletProcesses.open(folder)
      } catch {
        presentAppletError(error, as: String(localized: .appletOpenFailed(name: sender.title)))
      }
    }
  }
}

/// A sheet on the key window, or an alert of its own when Theseus shows none, as when an applet started it hidden.
@MainActor
func presentAppletError(_ error: any Error, as title: String) {
  if let window = NSApp.keyWindow { return showError(error, as: title, on: window) }

  let alert = NSAlert()

  alert.alertStyle = .warning
  alert.messageText = title
  alert.informativeText = error.localizedDescription
  NSApp.activate()
  alert.runModal()
}

/// Fills File > Open Theseus Applet with the library's applets by name as it opens.
@MainActor
public final class OpenAppletMenuDelegate: NSObject, NSMenuDelegate {
  private let services: AppServices

  public init(services: AppServices) { self.services = services }

  public func menuNeedsUpdate(_ menu: NSMenu) {
    let items = AppletProcesses.applets.map { folder in
      let item = NSMenuItem(title: services.applets.name(of: folder), action: #selector(AppActions.openApplet(_:)), keyEquivalent: "")
      item.representedObject = folder
      return item
    }

    if items.isEmpty {
      let none = NSMenuItem(title: String(localized: .menuFileOpenAppletNone), action: nil, keyEquivalent: "")
      none.isEnabled = false
      menu.items = [none]
      return
    }

    menu.items = items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  public func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}
