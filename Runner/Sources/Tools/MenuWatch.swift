import AppKit

/// Follows the menu open in the runner, if any. A menu runs its own tracking loop while it is open, so a press that opens one does
/// not return until it closes; the tools wait for the menu to open instead, read its items, and pick from it.
@MainActor
final class MenuWatch {
  static let shared = MenuWatch()

  private var tracking: NSMenu?
  /// Counts menus that opened, so a wait can tell one opened.
  private var opened = 0
  /// The title form_input named for a pop-up button whose menu is opening, and the answer once it is picked.
  private var wanted: String?
  private var picked: Result<String, RunnerFailure>?

  private init() {
    for (name, isOpening) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
      // Menus post on the main thread; a queue would hold the note while a menu tracks.
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
        nonisolated(unsafe) let menu = note.object as? NSMenu
        MainActor.assumeIsolated {
          guard let menu else { return }

          if isOpening { MenuWatch.shared.began(menu) } else { MenuWatch.shared.ended(menu) }
        }
      }
    }
  }

  /// The items of the open menu a press can pick: enabled, shown, and inside submenus rather than the items that open them.
  var items: [NSMenuItem] { tracking.map(Self.items(in:)) ?? [] }

  private static func items(in menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { item -> [NSMenuItem] in
      guard !item.isSeparatorItem, !item.isHidden, item.isEnabled else { return [] }

      return item.submenu.map(items(in:)) ?? [item]
    }
  }

  /// Sheets and popovers open over a scene's window, front last.
  func attached(to window: NSWindow) -> [NSWindow] {
    ([window.attachedSheet].compactMap(\.self) + (window.childWindows ?? [])).filter(\.isVisible)
  }

  /// The window that takes keys for a scene: a sheet or popover open over it, or the scene's own.
  func frontWindow(over window: NSWindow) -> NSWindow { attached(to: window).last ?? window }

  private func began(_ menu: NSMenu) {
    // A submenu opens inside the menu already tracking.
    guard tracking == nil else { return }

    tracking = menu
    opened += 1
    guard let title = wanted else { return }

    wanted = nil
    // A menu closed inside its own opening never finishes opening, and the next one to open says nothing, so the pick waits a turn.
    Self.soon { MenuWatch.shared.pick(title, in: menu) }
  }

  /// Runs `work` on a coming turn of the main run loop, in a menu's tracking loop too. A block on the main dispatch queue would not
  /// do: while one runs, the queue runs nothing else, so a menu opened from it would hold every task on the main actor.
  static func soon(_ work: @escaping @MainActor () -> Void) {
    nonisolated(unsafe) let work = work

    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { work() } }
  }

  private func pick(_ title: String, in menu: NSMenu) {
    let lowered = title.lowercased()
    let items = Self.items(in: menu)

    guard let item = items.first(where: { $0.title.lowercased() == lowered }) ?? items.first(where: { $0.title.lowercased().contains(lowered) }) else {
      _ = cancel()
      picked = .failure(RunnerFailure(description: "The menu has no item \"\(title)\"; it holds \(items.map { "\"\($0.title)\"" }.joined(separator: ", "))."))
      return
    }

    picked = .success(item.title)
    perform(item)
  }

  private func ended(_ menu: NSMenu) {
    guard menu === tracking else { return }

    tracking = nil
  }

  /// Closes the menu first, then runs the item's action, as when the item is clicked.
  private func perform(_ item: NSMenuItem) {
    tracking?.cancelTracking()
    tracking = nil
    guard let owner = item.menu else { return }

    Self.soon { owner.performActionForItem(at: owner.index(of: item)) }
  }

  /// Picks an item of the open menu by ref.
  func pick(_ item: NSMenuItem) throws -> String {
    guard tracking != nil, items.contains(item) else { throw RunnerFailure(description: "That menu item's menu has closed; read the tab again.") }

    perform(item)
    return item.title
  }

  func cancel() -> Bool {
    guard let tracking else { return false }

    tracking.cancelTracking()
    self.tracking = nil
    return true
  }

  /// Runs input on the next turn and returns once it was handled, or once a menu it opened started tracking, which holds the input
  /// until the menu closes.
  func settle(_ work: @escaping @MainActor () -> Void) async {
    let flag = Flag()
    let before = opened
    let deadline = ContinuousClock.now + .seconds(1)

    Self.soon {
      work()
      flag.isDone = true
    }

    while !flag.isDone, opened == before, ContinuousClock.now < deadline {
      do {
        try await Task.sleep(for: .milliseconds(10))
      } catch {
        return
      }
    }
  }

  /// Opens a pop-up button's menu with `press` and picks the item titled `title` as it opens.
  func choose(_ title: String, ref: Int, press: @escaping @MainActor () -> Void) async throws {
    // A click already opened it.
    if cancel() { try await Task.sleep(for: .milliseconds(50)) }

    wanted = title
    picked = nil
    await settle(press)

    for _ in 0..<50 where picked == nil && wanted == nil { try await Task.sleep(for: .milliseconds(10)) }

    wanted = nil

    switch picked {
    case .success: return
    case .failure(let failure): throw failure
    case nil: throw RunnerFailure(description: "ref \(ref) opened no menu.")
    }
  }

  @MainActor
  private final class Flag {
    var isDone = false
  }
}
