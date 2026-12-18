import AppKit
import TheseusCore

/// Presses a pop-up button and, once its menu is on screen, presses the item named `title` the way a click would. It answers once,
/// after the menu has closed and the item's action has run, or with the reason there is no pick.
@MainActor
final class MenuPick {
  private let title: String
  private let ref: Int
  private var continuation: CheckedContinuation<String, any Error>?
  private var observers: [any NSObjectProtocol] = []
  private var picked: String?
  private var popUp: AXUIElement?

  init(title: String, ref: Int, continuation: CheckedContinuation<String, any Error>) {
    self.title = title
    self.ref = ref
    self.continuation = continuation
  }

  func start(_ element: AXUIElement) {
    popUp = element
    observers = [
      NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [self] note in
        nonisolated(unsafe) let opened = note.object as? NSMenu

        MainActor.assumeIsolated { if let opened { choose(in: opened) } }
      },
      NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [self] _ in
        // The item's action runs after tracking ends, so the answer waits one more turn.
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated { if let picked { answer(.success("Picked \"\(picked)\".")) } } }
      },
    ]

    nonisolated(unsafe) let target = element

    // The press runs the menu's tracking loop and returns only once the menu closes.
    DispatchQueue.main.async { [self] in
      MainActor.assumeIsolated {
        if AXUIElementPerformAction(target, kAXPressAction as CFString) != .success { answer(.failure(ToolFailure("ref \(ref) could not be pressed."))) }
      }
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
      MainActor.assumeIsolated { answer(.failure(ToolFailure(picked == nil ? "ref \(ref) opened no menu." : "ref \(ref)'s menu did not close."))) }
    }
  }

  private func choose(in menu: NSMenu) {
    guard continuation != nil, picked == nil else { return }

    let items = Self.items(in: menu)
    let wanted = title.lowercased()

    guard let item = items.first(where: { $0.title.lowercased() == wanted }) ?? items.first(where: { $0.title.lowercased().contains(wanted) }) else {
      menu.cancelTracking()
      return answer(.failure(ToolFailure("ref \(ref)'s menu has no item \"\(title)\"; it holds \(items.map { "\"\($0.title)\"" }.joined(separator: ", ")).")))
    }

    picked = item.title

    // Tracking begins before the menu is on screen and has elements; a menu cancelled that early stays drawn after it closes.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
      MainActor.assumeIsolated {
        // A pop-up button's menu hangs from the button; a pull-down's from the app.
        let application = AXUIElementCreateApplication(getpid())
        let menus = [popUp].compactMap { $0 } + (ExtensionTree.attribute(application, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { ExtensionTree.role($0) == kAXMenuRole }

        guard let element = menus.lazy.compactMap({ Self.menuItem(item.title, in: $0) }).first, AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
          menu.cancelTracking()
          return answer(.failure(ToolFailure("ref \(ref)'s item \"\(item.title)\" could not be pressed.")))
        }
      }
    }
  }

  private func answer(_ result: Result<String, ToolFailure>) {
    guard let continuation else { return }

    self.continuation = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    continuation.resume(with: result.mapError { $0 as any Error })
  }

  /// The menu item element titled `title` under a menu element, in submenus too.
  private static func menuItem(_ title: String, in element: AXUIElement) -> AXUIElement? {
    for child in ExtensionTree.attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      if ExtensionTree.role(child) == kAXMenuItemRole, ExtensionTree.text(ExtensionTree.attribute(child, kAXTitleAttribute)) == title { return child }
      if let found = menuItem(title, in: child) { return found }
    }

    return nil
  }

  /// The items a pick can name: enabled, shown, and inside submenus rather than the items that open them.
  private static func items(in menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { item -> [NSMenuItem] in
      guard !item.isSeparatorItem, !item.isHidden, item.isEnabled else { return [] }

      return item.submenu.map(items(in:)) ?? [item]
    }
  }
}
