import AppKit
import TheseusCore
import TheseusUI

/// File > New Theseus App… and File > Open App.
extension AppServices {
  /// Asks for a name, makes the app and opens it.
  public func newTheseusApp() {
    let alert = NSAlert()
    let field = NSTextField(string: "")

    field.placeholderString = String(localized: .appNewName)
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
    alert.messageText = String(localized: .appNewTitle)
    alert.accessoryView = field
    alert.addButton(withTitle: String(localized: .appNewCreate))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.window.initialFirstResponder = field

    let create = { [unowned self] (response: NSApplication.ModalResponse) in
      let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard response == .alertFirstButtonReturn, !name.isEmpty else { return }

      Task {
        do {
          try await appHost.make(named: name)
        } catch {
          presentAppError(error, as: String(localized: .appNewFailed))
        }
      }
    }

    guard let window = NSApp.keyWindow else { return create(alert.runModal()) }

    alert.beginSheetModal(for: window, completionHandler: create)
  }

  /// Opens the app an Open App item holds.
  public func openApp(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    Task {
      do {
        try await appHost.open(folder)
      } catch {
        presentAppError(error, as: String(localized: .appOpenFailed(name: sender.title)))
      }
    }
  }
}

/// A sheet on the key window, or an alert of its own when Theseus shows none, as when an app started it hidden.
@MainActor
func presentAppError(_ error: any Error, as title: String) {
  if let window = NSApp.keyWindow { return showError(error, as: title, on: window) }

  let alert = NSAlert()

  alert.alertStyle = .warning
  alert.messageText = title
  alert.informativeText = error.localizedDescription
  NSApp.activate()
  alert.runModal()
}

/// Fills File > Open App with the library's apps by name as it opens.
@MainActor
public final class OpenAppMenuDelegate: NSObject, NSMenuDelegate {
  private let services: AppServices

  public init(services: AppServices) { self.services = services }

  public func menuNeedsUpdate(_ menu: NSMenu) {
    let items = AppHost.apps.map { folder in
      let item = NSMenuItem(title: services.extensionLoader.name(of: folder), action: #selector(AppActions.openApp(_:)), keyEquivalent: "")
      item.representedObject = folder
      return item
    }

    if items.isEmpty {
      let none = NSMenuItem(title: String(localized: .menuFileOpenAppNone), action: nil, keyEquivalent: "")
      none.isEnabled = false
      menu.items = [none]
      return
    }

    menu.items = items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  public func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}
