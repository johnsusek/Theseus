import AppKit

/// The Conversation menu's submenus, whose items come from the conversation in front, as the prompt row's pull-downs' do.
package enum SessionMenu: Int {
  case model = 1, effort, mode, transcript, folder, lens
}

/// `text` followed by the menu bar shortcut for `action`, for a control's tooltip; just `text` when the command has none.
@MainActor
package func withShortcut(_ text: String, _ action: Selector, tag: Int? = nil) -> String {
  guard let item = menuBarItem(sending: action, tag: tag) else { return text }

  let key = item.keyEquivalent
  let modifiers = item.keyEquivalentModifierMask.union(key != key.lowercased() ? .shift : [])
  let names: [String: String] = ["\r": "\u{21A9}", "\u{1b}": "\u{238B}", "\u{8}": "\u{232B}", "\u{7f}": "\u{232B}", "\t": "\u{21E5}", " ": "Space"]
  let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"), (.command, "\u{2318}")]
  let shortcut = symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + (names[key] ?? key.uppercased())
  return "\(text) (\(shortcut))"
}

/// The visible menu bar item with a shortcut that sends `action`, with `tag` for items that share one.
@MainActor
private func menuBarItem(sending action: Selector, tag: Int?) -> NSMenuItem? {
  var menus = [NSApp.mainMenu].compactMap(\.self)

  while let menu = menus.popLast() {
    for item in menu.items {
      if let submenu = item.submenu { menus.append(submenu) }

      if item.action == action, tag == nil || item.tag == tag, !item.isHidden, !item.keyEquivalent.isEmpty { return item }
    }
  }

  return nil
}
