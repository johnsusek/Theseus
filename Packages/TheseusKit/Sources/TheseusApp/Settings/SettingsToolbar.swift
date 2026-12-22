import AppKit

/// The Settings window's toolbar: Back and Forward over the content, and the search field at the trailing end, which the picked
/// section's list matches and which Models leaves disabled.
@MainActor
final class SettingsToolbar: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let items: [NSToolbarItem.Identifier] = [.sidebarTrackingSeparator, .sessionBack, .sessionForward, .flexibleSpace, .search]
  private unowned let host: SettingsWindowController
  private let toolbar = NSToolbar(identifier: "SettingsWindowToolbar")
  private var back: NSToolbarItem?
  private var forward: NSToolbarItem?
  private var search: NSSearchToolbarItem?
  private let backMenu = NSMenu()
  private let forwardMenu = NSMenu()

  init(window: NSWindow, host: SettingsWindowController) {
    self.host = host
    super.init()
    backMenu.delegate = self
    forwardMenu.delegate = self
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = false
    window.toolbar = toolbar
  }

  /// Shows whether Back and Forward have somewhere to go and whether the picked section can be searched.
  func refresh() {
    back?.validate()
    forward?.validate()
    search?.isEnabled = host.canSearch
  }

  func focusSearch() {
    guard host.canSearch else { return }

    search?.beginSearchInteraction()
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.items }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.items }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    switch itemIdentifier {
    case .sessionBack, .sessionForward:
      let item = HistoryToolbarItem(itemIdentifier, menu: itemIdentifier == .sessionBack ? backMenu : forwardMenu, target: host)
      item.isNavigational = true
      item.autovalidates = false

      if itemIdentifier == .sessionBack { back = item } else { forward = item }

      item.validate()
      return item
    case .search:
      let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
      item.label = String(localized: .toolbarSearch)
      item.preferredWidthForSearchField = 200
      item.autovalidates = false
      item.isEnabled = host.canSearch
      item.searchField.sendsSearchStringImmediately = true
      item.searchField.target = self
      item.searchField.action = #selector(searchChanged(_:))
      search = item
      return item
    default:
      return nil
    }
  }

  /// A long press on Back or Forward lists the places in that direction.
  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = host.historyItems(forward: menu === forwardMenu) }

  @objc private func searchChanged(_ sender: NSSearchField) { host.find(sender.stringValue) }
}
