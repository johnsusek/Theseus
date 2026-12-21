import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

extension NSToolbarItem.Identifier {
  static let projectsFilter = NSToolbarItem.Identifier("projectsFilter")
  static let projectsGroupBy = NSToolbarItem.Identifier("projectsGroupBy")
  static let projectsSortBy = NSToolbarItem.Identifier("projectsSortBy")
  static let projectsView = NSToolbarItem.Identifier("projectsView")
  static let projectsPreview = NSToolbarItem.Identifier("projectsPreview")
}

/// The Projects window's toolbar. New Conversation sits over the sidebar. Over the conversations, Back, Forward and Next Needing
/// Attention lead the title, the filter, Group By, Sort By and Table or Tiles follow it, and Show Preview and the field sit at the trailing end. The items
/// that act on the conversations disable while a section's pane shows in their place.
@MainActor
final class ProjectsToolbar: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let defaultItems: [NSToolbarItem.Identifier] = [
    .toggleSidebar, .flexibleSpace, .newConversation, .sidebarTrackingSeparator, .sessionBack, .sessionForward, .nextNeedingAttention, .projectsFilter,
    .projectsGroupBy, .projectsSortBy, .projectsView, .flexibleSpace, .projectsPreview, .search
  ]
  private static let conversationItems: [NSToolbarItem.Identifier] = [.projectsFilter, .projectsGroupBy, .projectsSortBy, .projectsView]
  private unowned let host: ProjectsWindowController
  private let toolbar = NSToolbar(identifier: "ProjectsWindowToolbar")
  /// The items in the toolbar, which `refresh()` keeps current.
  private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
  private let backMenu = NSMenu()
  private let forwardMenu = NSMenu()

  init(window: NSWindow, host: ProjectsWindowController) {
    self.host = host
    super.init()
    backMenu.delegate = self
    forwardMenu.delegate = self
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = true
    toolbar.autosavesConfiguration = true
    window.toolbar = toolbar
  }

  private var search: NSSearchToolbarItem? { items[.search] as? NSSearchToolbarItem }

  /// Whether the field is in the toolbar to take focus.
  var showsSearch: Bool { toolbar.isVisible && toolbar.items.contains { $0 === search } }

  func focusSearch() {
    guard showsSearch else { return }

    search?.beginSearchInteraction()
  }

  /// Shows the window's state on the items: which are enabled, the filter's fill, the view picked, where New Conversation starts and
  /// what the field searches.
  func refresh() {
    let style = host.style
    let listsConversations = host.pane == nil

    for identifier in Self.conversationItems {
      items[identifier]?.isEnabled = listsConversations
    }

    if let view = items[.projectsView] as? NSToolbarItemGroup {
      view.selectedIndex = style.showsTiles ? 1 : 0

      for item in view.subitems { item.isEnabled = listsConversations }
    }

    if let filter = items[.projectsFilter] {
      filter.image = NSImage(systemSymbolName: style.filter.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle", accessibilityDescription: filter.label)
      filter.toolTip = withShortcut(String(localized: style.filter.isOn ? .projectsToolbarFilterOff : .projectsToolbarFilterOn), #selector(ProjectsWindowController.toggleConversationFilter(_:)))
    }

    items[.sessionBack]?.isEnabled = host.canGoBack
    items[.sessionForward]?.isEnabled = host.canGoForward
    items[.projectsPreview]?.toolTip = String(localized: style.showsPreview ? .projectsHidePreview : .projectsShowPreview)
    items[.newConversation]?.toolTip = withShortcut(host.newConversationProject.map { String(localized: .projectsToolbarNewConversationIn(project: $0.name)) } ?? String(localized: .menuFileNewConversation), #selector(ProjectsWindowController.newConversation(_:)))
    search?.searchField.placeholderString = String(localized: host.sidebar.section == .search ? .projectsToolbarSearchConversations : .projectsFilter)
    showAttention()
  }

  /// The tray badges orange while a listed conversation waits and blue while one is only unread, as in project windows. Reading the
  /// conversations inside `keepCurrent` follows their changes.
  func showAttention() {
    guard let item = items[.nextNeedingAttention] else { return }

    let counts = AttentionCounts(host.pane == nil ? host.list.listedSessions.filter { !$0.isArchived } : [])
    item.isEnabled = counts.needingAttention > 0

    guard item.isEnabled else {
      item.image = NSImage(systemSymbolName: "tray", accessibilityDescription: item.label)
      return
    }

    let palette = NSImage.SymbolConfiguration(paletteColors: [counts[.waiting] > 0 ? .systemOrange : .systemBlue, .labelColor])
    item.image = NSImage(systemSymbolName: "tray.badge", accessibilityDescription: item.label)?.withSymbolConfiguration(palette)
  }

  // MARK: Items

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems + [.space] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    guard let item = makeItem(itemIdentifier) else { return nil }

    // The items show the window's state themselves, so AppKit's validation stays out.
    item.autovalidates = false

    guard flag else { return item }

    items[itemIdentifier] = item
    refresh()
    return item
  }

  private func makeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
    switch identifier {
    case .newConversation:
      let item = pullDown(identifier, String(localized: .menuFileNewConversation), "square.and.pencil", items: [NSMenuItem(), chooseFolderItem()])
      item.action = #selector(ProjectsWindowController.newConversation(_:))
      item.menu.delegate = self
      return item
    case .sessionBack, .sessionForward:
      let isBack = identifier == .sessionBack
      let title = String(localized: isBack ? .menuConversationBack : .menuConversationForward)
      let action = isBack ? #selector(ProjectsWindowController.goBack(_:)) : #selector(ProjectsWindowController.goForward(_:))
      let item = HistoryToolbarItem(itemIdentifier: identifier)
      item.label = title
      item.toolTip = withShortcut(title, action)
      item.image = NSImage(systemSymbolName: isBack ? "chevron.left" : "chevron.right", accessibilityDescription: title)
      item.showsIndicator = false
      item.menu = isBack ? backMenu : forwardMenu
      item.target = host
      item.action = action
      item.isNavigational = true
      return item
    case .nextNeedingAttention:
      let item = button(identifier, String(localized: .menuConversationNextNeedingAttention), "tray", #selector(ProjectsWindowController.showNextNeedingAttention(_:)))
      item.toolTip = withShortcut(item.label, #selector(ProjectsWindowController.showNextNeedingAttention(_:)))
      item.isNavigational = true
      return item
    case .projectsFilter:
      let item = pullDown(identifier, String(localized: .projectsFilter), "line.3.horizontal.decrease.circle", items: filterItems())
      item.action = #selector(ProjectsWindowController.toggleConversationFilter(_:))
      return item
    case .projectsGroupBy:
      let project = NSMenuItem(title: String(localized: .projectsGroupingProject), action: #selector(ProjectsWindowController.groupByProject(_:)), keyEquivalent: "")
      return pullDown(identifier, String(localized: .menuViewGroupBy), "rectangle.3.group", items: [project] + sidebarMenuItems(.grouping, nil))
    case .projectsSortBy:
      return pullDown(identifier, String(localized: .menuViewSortBy), "arrow.up.arrow.down", items: sidebarMenuItems(.order, nil))
    case .projectsView:
      let labels = [String(localized: .projectsToolbarTable), String(localized: .projectsToolbarTiles)]
      let images = zip(["tablecells", "square.grid.2x2"], labels).compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: $1) }
      let group = NSToolbarItemGroup(itemIdentifier: identifier, images: images, selectionMode: .selectOne, labels: labels, target: self, action: #selector(pickView(_:)))
      group.label = String(localized: .menuView)

      for (item, label) in zip(group.subitems, labels) {
        item.toolTip = label
        item.autovalidates = false
      }

      return group
    case .projectsPreview:
      return button(identifier, String(localized: .projectsToolbarPreview), "rectangle.bottomthird.inset.filled", #selector(ProjectsWindowController.togglePreview(_:)))
    case .search:
      let item = NSSearchToolbarItem(itemIdentifier: identifier)
      item.label = String(localized: .toolbarSearch)
      item.preferredWidthForSearchField = 200
      item.searchField.sendsSearchStringImmediately = true
      item.searchField.stringValue = host.search
      item.searchField.target = self
      item.searchField.action = #selector(searchChanged(_:))
      return item
    default:
      return nil
    }
  }

  private func button(_ identifier: NSToolbarItem.Identifier, _ title: String, _ symbol: String, _ action: Selector) -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.label = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.target = host
    item.action = action
    return item
  }

  /// A pull-down whose items reach the window, which checks the current ones as the menu opens. The menu is filled before the item
  /// gets it, as a menu changed later loses its first item to the pull-down's title.
  private func pullDown(_ identifier: NSToolbarItem.Identifier, _ title: String, _ symbol: String, items: [NSMenuItem]) -> NSMenuToolbarItem {
    let item = NSMenuToolbarItem(itemIdentifier: identifier)
    let menu = NSMenu(title: title)

    for menuItem in items where menuItem.target == nil && menuItem.action != nil { menuItem.target = host }

    menu.items = items
    item.label = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.target = host
    item.menu = menu
    return item
  }

  /// View > Filter By's items: what the filter keeps, then Show Archived.
  private func filterItems() -> [NSMenuItem] {
    let statuses = SidebarStatus.allCases.map { status in
      let item = NSMenuItem(title: status.title, action: #selector(ProjectsWindowController.filterByStatus(_:)), keyEquivalent: "")
      item.tag = status.rawValue
      return item
    }
    let pinned = NSMenuItem(title: String(localized: SidebarSection.pinnedTitle), action: #selector(ProjectsWindowController.filterPinned(_:)), keyEquivalent: "")
    let archived = NSMenuItem(title: String(localized: .projectsShowArchived), action: #selector(ProjectsWindowController.toggleShowArchived(_:)), keyEquivalent: "")
    return statuses + [.separator(), pinned, .separator(), archived]
  }

  private func chooseFolderItem() -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: .projectsToolbarChooseFolder), action: #selector(AppDelegate.openProject(_:)), keyEquivalent: "")
    item.target = host.app
    return item
  }

  /// New Conversation's menu: the listed projects, then Choose Folder…. A pull-down takes the first item of a menu rebuilt as it opens
  /// as its title and leaves it out, so a blank one leads.
  func menuNeedsUpdate(_ menu: NSMenu) {
    // A long press on Back or Forward lists the places in that direction.
    guard menu !== backMenu, menu !== forwardMenu else { return menu.items = host.historyItems(forward: menu === forwardMenu) }

    let projects = host.layout.projects.map { entry in
      let item = NSMenuItem(title: entry.project.name, action: #selector(ProjectsWindowController.newConversationInProject(_:)), keyEquivalent: "")
      item.target = host
      item.representedObject = entry.project.path
      return item
    }

    menu.items = [NSMenuItem()] + projects + (projects.isEmpty ? [] : [.separator()]) + [chooseFolderItem()]
  }

  // MARK: Actions

  @objc private func pickView(_ sender: Any?) {
    guard let view = items[.projectsView] as? NSToolbarItemGroup else { return }

    host.style.showsTiles = view.selectedIndex == 1
  }

  @objc private func searchChanged(_ sender: NSSearchField) { host.find(sender.stringValue) }
}
