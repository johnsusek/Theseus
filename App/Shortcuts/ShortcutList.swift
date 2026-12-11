import AppKit

/// A top-level menu's commands that have a shortcut.
struct ShortcutSection: Identifiable {
  let id: Int
  let title: String
  let shortcuts: [Shortcut]
  var rows: Int { shortcuts.count + 2 }
}

struct Shortcut: Identifiable {
  let id: Int
  let title: String
  let keys: String
  let isEnabled: Bool
}

/// Reads the menu bar as it stands now, so the list follows the key window and each menu's own validation.
@MainActor
func shortcutSections(_ menuBar: NSMenu) -> [ShortcutSection] {
  menuBar.items.enumerated().compactMap { index, item in
    guard let submenu = item.submenu else { return nil }

    var shortcuts: [Shortcut] = []
    collect(submenu, into: &shortcuts)
    return shortcuts.isEmpty ? nil : ShortcutSection(id: index, title: submenu.title, shortcuts: shortcuts)
  }
}

/// Fills dynamic menus the way opening them would, then validates, so enabled state matches what the shortcut would do.
@MainActor
private func collect(_ menu: NSMenu, into shortcuts: inout [Shortcut]) {
  menu.delegate?.menuNeedsUpdate?(menu)
  menu.update()

  for item in menu.items where !item.isHidden && !item.isSeparatorItem {
    if let submenu = item.submenu {
      collect(submenu, into: &shortcuts)
      continue
    }

    guard !item.keyEquivalent.isEmpty else { continue }

    shortcuts.append(Shortcut(id: shortcuts.count, title: item.title, keys: keyLabel(item), isEnabled: item.isEnabled))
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

/// The shortcut as the menu draws it: Control, Option, Shift, Command, then the key. An uppercase key implies Shift.
private func keyLabel(_ item: NSMenuItem) -> String {
  let flags = item.keyEquivalentModifierMask
  let key = item.keyEquivalent
  var label = ""

  if flags.contains(.control) { label += "\u{2303}" }
  if flags.contains(.option) { label += "\u{2325}" }
  if flags.contains(.shift) || key != key.lowercased() { label += "\u{21E7}" }
  if flags.contains(.command) { label += "\u{2318}" }

  return label + (keyNames[key] ?? key.uppercased())
}
