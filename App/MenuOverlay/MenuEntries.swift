import AppKit

/// A top-level menu's commands, with each submenu's title as a heading over its items.
struct MenuSection: Identifiable {
  let id: Int
  let title: String
  let entries: [MenuEntry]
  var rows: Int { entries.count + 2 }
}

/// A command with a shortcut, or a submenu heading when `item` is nil.
struct MenuEntry: Identifiable {
  let id: Int
  let title: String
  var symbols = ""
  var key = ""
  var modifiers: NSEvent.ModifierFlags = []
  var item: NSMenuItem?
}

/// Reads the menu bar as it stands now, so the list follows the key window and each menu's own validation.
/// Edit, Services and Help are left out, and so are rows that stand for data (conversations, projects, models) rather than commands.
@MainActor
func menuSections(_ menuBar: NSMenu) -> [MenuSection] {
  let edit = String(localized: .menuEdit)

  return menuBar.items.enumerated().compactMap { index, item in
    guard let submenu = item.submenu, submenu.title != edit, submenu !== NSApp.helpMenu else { return nil }

    var entries: [MenuEntry] = []
    collect(submenu, into: &entries)
    return entries.isEmpty ? nil : MenuSection(id: index, title: submenu.title, entries: entries)
  }
}

/// Fills dynamic menus the way opening them would, then validates, so enabled state matches what the command would do.
@MainActor
private func collect(_ menu: NSMenu, into entries: inout [MenuEntry]) {
  menu.delegate?.menuNeedsUpdate?(menu)
  menu.update()

  for item in menu.items where !item.isHidden && !item.isAlternate && !item.isSeparatorItem && item.view == nil && item.representedObject == nil {
    if let submenu = item.submenu {
      guard submenu !== NSApp.servicesMenu else { continue }

      let heading = entries.count
      entries.append(MenuEntry(id: heading, title: item.title))
      collect(submenu, into: &entries)

      if entries.count == heading + 1 { entries.removeLast() }

      continue
    }

    let key = item.keyEquivalent
    guard !key.isEmpty, item.isEnabled, let action = item.action, !action.description.hasPrefix("_") else { continue }

    var modifiers = item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift, .function])

    if key != key.lowercased() { modifiers.insert(.shift) }

    entries.append(MenuEntry(id: entries.count, title: item.title, symbols: modifierSymbols(modifiers), key: keyNames[key] ?? key.uppercased(), modifiers: modifiers, item: item))
  }
}

private let keyNames: [String: String] = [
  "\r": "\u{21A9}",
  "\u{1b}": "\u{238B}",
  "\t": "\u{21E5}",
  "\u{8}": "\u{232B}",
  "\u{7f}": "\u{232B}",
  " ": "\u{2423}",
  String(UnicodeScalar(NSDeleteFunctionKey)!): "\u{2326}",
  String(UnicodeScalar(NSUpArrowFunctionKey)!): "\u{2191}",
  String(UnicodeScalar(NSDownArrowFunctionKey)!): "\u{2193}",
  String(UnicodeScalar(NSLeftArrowFunctionKey)!): "\u{2190}",
  String(UnicodeScalar(NSRightArrowFunctionKey)!): "\u{2192}"
]

/// The modifiers in the order the menu draws them: Control, Option, Shift, Command.
private func modifierSymbols(_ modifiers: NSEvent.ModifierFlags) -> String {
  var label = ""

  if modifiers.contains(.control) { label += "\u{2303}" }
  if modifiers.contains(.option) { label += "\u{2325}" }
  if modifiers.contains(.shift) { label += "\u{21E7}" }
  if modifiers.contains(.command) { label += "\u{2318}" }

  return label
}
