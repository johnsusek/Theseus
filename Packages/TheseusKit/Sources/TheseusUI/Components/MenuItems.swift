import AppKit
import ClaudeWorkspace
import TheseusCore

extension NSMenuItem {
  /// Sets the item's image and asks for it to show, since macOS 27 hides menu item images unless asked.
  package func showImage(_ image: NSImage?) {
    self.image = image

    if #available(macOS 27, *) { preferredImageVisibility = .visible }
  }

  /// Shows the shortcut the menu bar gives the same action and tag, or `command` when the item's own action differs, so a context
  /// menu teaches it.
  @MainActor package func showMenuBarShortcut(of command: Selector? = nil) {
    guard let action = command ?? action, let shortcut = NSApp.mainMenu?.shortcutItem(for: action, tag: tag) else { return }

    keyEquivalent = shortcut.keyEquivalent
    keyEquivalentModifierMask = shortcut.keyEquivalentModifierMask
  }

  /// A conversation's item with its status `mark` and the mark's label as its tooltip. `slotted` centers the mark in a 16-point image
  /// that stays blank without one, so the names of one menu line up; otherwise the item shows the mark's own image, or none.
  @MainActor package static func session(_ session: Session, mark: Mark?, slotted: Bool, action: Selector, target: AnyObject) -> NSMenuItem {
    let item = NSMenuItem(title: session.rowTitle, action: action, keyEquivalent: "")
    item.target = target
    item.representedObject = session
    item.toolTip = mark?.label

    guard slotted else {
      item.showImage(mark?.image)
      return item
    }

    let slot = 16.0
    let image = NSImage(size: NSSize(width: slot, height: slot), flipped: false) { rect in
      // Drawn when the menu draws, so the colors follow its appearance.
      guard let symbol = mark?.image else { return true }

      let size = symbol.size
      symbol.draw(in: NSRect(x: (slot - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
      return true
    }

    image.accessibilityDescription = mark?.label
    item.showImage(image)
    return item
  }
}

private extension NSMenu {
  func shortcutItem(for action: Selector, tag: Int) -> NSMenuItem? {
    for item in items {
      if item.action == action, item.tag == tag, !item.isHidden, !item.keyEquivalent.isEmpty { return item }

      if let found = item.submenu?.shortcutItem(for: action, tag: tag) { return found }
    }

    return nil
  }
}
