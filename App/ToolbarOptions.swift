import AppKit

/// The toolbar looks View > Toolbar switches, shared by every window.
enum ToolbarOption: Int, CaseIterable {
  case compact, bordered, prominent

  static let changed = Notification.Name("ToolbarOptionChanged")

  var title: LocalizedStringResource { [.toolbarStyleCompact, .toolbarStyleBordered, .toolbarStyleProminent][rawValue] }
  var isOn: Bool { UserDefaults.standard.bool(forKey: "Toolbar.\(self)") }

  func toggle() {
    UserDefaults.standard.set(!isOn, forKey: "Toolbar.\(self)")
    NotificationCenter.default.post(name: Self.changed, object: nil)
  }

  @MainActor static func style(_ item: NSToolbarItem) {
    item.isBordered = bordered.isOn
    item.style = prominent.isOn ? .prominent : .plain
  }

  @MainActor static func apply(to window: NSWindow) {
    window.toolbarStyle = compact.isOn ? .unifiedCompact : .unified

    for item in window.toolbar?.items ?? [] {
      style(item)
      (item as? NSToolbarItemGroup)?.subitems.forEach(style)
    }
  }
}

extension AppDelegate: NSMenuItemValidation {
  @objc func toggleToolbarOption(_ sender: NSMenuItem) { ToolbarOption(rawValue: sender.tag)?.toggle() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard menuItem.action == #selector(toggleToolbarOption(_:)), let option = ToolbarOption(rawValue: menuItem.tag) else { return true }

    menuItem.state = option.isOn ? .on : .off
    return true
  }
}
