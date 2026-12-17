import AppKit
import ArtifactWire

/// The windows the artifact opens beside its own: menus, popovers and sheets. They show on screen over the tab, since the helper
/// window sits unseen at the tab's place just above the Theseus window, and take the user's clicks themselves.
extension Stage {
  struct MenuPick {
    let title: String
    let request: Int
    let ref: Int
    let element: AXUIElement
  }

  func place(_ placement: Placement?) {
    guard let placement else { return park() }

    window.setFrameTopLeftPoint(NSPoint(x: placement.x, y: placement.top))
  }

  /// Moves the window off screen with the popovers and sheets attached to it. A menu does not move with it, so it closes.
  func park() {
    trackingMenu?.cancelTracking()
    window.setFrameTopLeftPoint(NSPoint(x: -20000, y: -20000))
  }

  /// Closes the open menu and popovers, as a click in another app does. Escape closes a popover the way its own key would.
  func dismiss() {
    trackingMenu?.cancelTracking()

    for popover in NSApp.windows where popover.isVisible && popover.parent != nil && popover.sheetParent == nil {
      guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { continue }

      popover.sendEvent(escape)
    }
  }

  /// Lets Theseus take the front back once the click that made the helper active is over, since a change of app during the press
  /// cancels it. The button comes up before the app has handled the release, so the release must also be out of the queue and no
  /// control still tracking it. A popover closes when its app stops being active, so the front stays here until it closes.
  func yieldFront() {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else { return }

    let isPressing = NSEvent.pressedMouseButtons != 0 || RunLoop.current.currentMode == .eventTracking || NSApp.nextEvent(matching: [.leftMouseUp, .rightMouseUp], until: .distantPast, inMode: .default, dequeue: false) != nil
    let hasPopover = NSApp.windows.contains { $0.isVisible && $0.parent != nil && $0.sheetParent == nil }

    guard !isPressing, !hasPopover else {
      return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.yieldFront() }
    }

    guard let theseus = NSRunningApplication(processIdentifier: getppid()) else { return }

    NSApp.yieldActivation(to: theseus)
    send(.yieldedFront)
  }

  /// The frontmost sheet or popover under a screen point, or the helper window when none is.
  func window(at point: NSPoint) -> NSWindow {
    NSWindow.windowNumbers(options: [])?.lazy.compactMap { NSApp.window(withWindowNumber: $0.intValue) }.first { $0.isVisible && $0.frame.contains(point) && ($0.sheetParent != nil || $0.parent != nil) } ?? window
  }

  // MARK: Menus

  func menuOpened(_ menu: NSMenu) {
    // A submenu opens inside the menu already tracking.
    guard trackingMenu == nil else { return }

    trackingMenu = menu
    answerContextMenu(shown: true)
    guard let pick = menuPick else { return }

    menuPick = nil
    choose(pick, in: menu)
  }

  func menuClosed(_ menu: NSMenu) {
    guard menu === trackingMenu else { return }

    trackingMenu = nil
    wake()
  }

  func answerContextMenu(shown: Bool) {
    guard isAwaitingContextMenu else { return }

    isAwaitingContextMenu = false
    send(.contextMenu(shown: shown))
  }

  /// Picks the item form_input named from a menu that has just opened: the menu closes first, then the item's action runs, as when
  /// the item is clicked.
  private func choose(_ pick: MenuPick, in menu: NSMenu) {
    let items = Self.items(in: menu)
    let wanted = pick.title.lowercased()

    menu.cancelTracking()

    guard let item = items.first(where: { $0.title.lowercased() == wanted }) ?? items.first(where: { $0.title.lowercased().contains(wanted) }), let owner = item.menu else {
      let titles = items.map { "\"\($0.title)\"" }.joined(separator: ", ")

      return send(.valueSet(request: pick.request, value: "", failure: "ref \(pick.ref)'s menu has no item \"\(pick.title)\"; it holds \(titles)."))
    }

    DispatchQueue.main.async { [weak self] in
      owner.performActionForItem(at: owner.index(of: item))
      guard let self else { return }

      send(.valueSet(request: pick.request, value: Self.text(attribute(pick.element, kAXValueAttribute)), failure: nil))
      wake()
    }
  }

  /// The items a pick can name: enabled, shown, and inside submenus rather than the items that open them.
  private static func items(in menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { item -> [NSMenuItem] in
      guard !item.isSeparatorItem, !item.isHidden, item.isEnabled else { return [] }

      return item.submenu.map(items(in:)) ?? [item]
    }
  }
}
