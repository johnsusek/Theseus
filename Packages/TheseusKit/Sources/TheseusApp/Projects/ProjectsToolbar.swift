import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

extension NSToolbarItem.Identifier {
  static let projectsArrangement = NSToolbarItem.Identifier("projectsArrangement")
  static let projectsFilter = NSToolbarItem.Identifier("projectsFilter")
  static let projectsGroupBy = NSToolbarItem.Identifier("projectsGroupBy")
  static let projectsSortBy = NSToolbarItem.Identifier("projectsSortBy")
  static let projectsPreview = NSToolbarItem.Identifier("projectsPreview")
  static let projectsListView = NSToolbarItem.Identifier("projectsListView")
}

/// The Projects window's toolbar. The sidebar's arrangement and New Conversation sit over the sidebar. Over the conversations, Back,
/// Forward, the Table or Icons picker and Next Needing Attention lead the title, the filter, Group By and Sort By follow it, and Show
/// Preview and the field sit at the trailing end. The items that act on the conversations disable while a section's pane shows in
/// their place.
@MainActor
final class ProjectsToolbar: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let defaultItems: [NSToolbarItem.Identifier] = [
    .toggleSidebar, .projectsArrangement, .flexibleSpace, .newConversation, .sidebarTrackingSeparator, .sessionBack, .sessionForward, .projectsListView, .nextNeedingAttention, .projectsFilter,
    .projectsGroupBy, .projectsSortBy, .flexibleSpace, .projectsPreview, .search
  ]
  private static let conversationItems: [NSToolbarItem.Identifier] = [.projectsFilter, .projectsGroupBy, .projectsSortBy]
  private unowned let host: ProjectsWindowController
  private let toolbar = NSToolbar(identifier: "ProjectsWindowToolbar")
  /// The items in the toolbar, which `refresh()` keeps current.
  private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
  private let backMenu = NSMenu()
  private let forwardMenu = NSMenu()
  /// By section or by project, in the order of `arrangements`.
  private lazy var arrangementPicker: NSSegmentedControl = {
    let titles = [String(localized: .projectsArrangeSections), String(localized: .projectsArrangeProjects)]
    let images = ["list.bullet", "folder"].enumerated().map { index, symbol in NSImage(systemSymbolName: symbol, accessibilityDescription: titles[index]) ?? NSImage() }
    let control = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(arrange(_:)))

    for (index, title) in titles.enumerated() { control.setToolTip(title, forSegment: index) }

    return control
  }()
  private let arrangements: [ProjectsArrangement] = [.sections, .projects]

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

  /// Shows the window's state on the items: which are enabled, the filter's fill and where New Conversation starts.
  func refresh() {
    let style = host.style
    let listsConversations = host.pane == nil

    for identifier in Self.conversationItems {
      items[identifier]?.isEnabled = listsConversations
    }

    if let filter = items[.projectsFilter] {
      filter.image = NSImage(systemSymbolName: style.filter.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle", accessibilityDescription: filter.label)
      filter.toolTip = withShortcut(String(localized: style.filter.isOn ? .projectsToolbarFilterOff : .projectsToolbarFilterOn), #selector(ProjectsWindowController.toggleConversationFilter(_:)))
    }

    arrangementPicker.selectedSegment = arrangements.firstIndex(of: host.sidebar.arrangement) ?? 0
    (items[.projectsListView] as? NSToolbarItemGroup)?.selectedIndex = host.showsIcons ? 1 : 0
    items[.sessionBack]?.validate()
    items[.sessionForward]?.validate()
    items[.projectsPreview]?.toolTip = String(localized: style.showsPreview ? .projectsHidePreview : .projectsShowPreview)
    items[.newConversation]?.toolTip = withShortcut(host.newConversationProject.map { String(localized: .projectsToolbarNewConversationIn(project: $0.name)) } ?? String(localized: .menuFileNewConversation), #selector(ProjectsWindowController.newConversation(_:)))
    showAttention()
  }

  /// The tray badges orange while a listed conversation waits and blue while one is only unread, as in project windows. Reading the
  /// conversations inside `keepCurrent` follows their changes.
  func showAttention() {
    guard let item = items[.nextNeedingAttention] else { return }

    let counts = AttentionCounts(host.pane == nil ? host.table.listedSessions.filter { !$0.isArchived } : [])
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
    guard let item = makeItem(itemIdentifier, forToolbar: flag) else { return nil }

    // The items show the window's state themselves, so AppKit's validation stays out.
    item.autovalidates = false

    guard flag else { return item }

    items[itemIdentifier] = item
    refresh()
    return item
  }

  /// Only the item for the toolbar, not the one for its customization palette, holds the arrangement picker.
  private func makeItem(_ identifier: NSToolbarItem.Identifier, forToolbar: Bool) -> NSToolbarItem? {
    switch identifier {
    case .projectsArrangement:
      let item = NSToolbarItem(itemIdentifier: identifier)
      item.label = String(localized: .projectsArrangeBy)
      item.paletteLabel = item.label

      if forToolbar {
        item.view = arrangementPicker
      } else {
        item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: item.label)
      }

      return item
    case .projectsListView:
      let labels = [String(localized: .projectsViewTable), String(localized: .projectsViewIcons)]
      let images = ["list.bullet", "square.grid.2x2"].enumerated().map { index, symbol in NSImage(systemSymbolName: symbol, accessibilityDescription: labels[index]) ?? NSImage() }
      let item = NSToolbarItemGroup(itemIdentifier: identifier, images: images, selectionMode: .selectOne, labels: labels, target: host, action: #selector(ProjectsWindowController.pickListView(_:)))
      item.label = String(localized: .projectsViewLabel)
      item.paletteLabel = item.label
      item.selectedIndex = host.showsIcons ? 1 : 0
      return item
    case .newConversation:
      let item = pullDown(identifier, String(localized: .menuFileNewConversation), "square.and.pencil", items: [NSMenuItem(), chooseFolderItem()])
      item.action = #selector(ProjectsWindowController.newConversation(_:))
      item.menu.delegate = self
      return item
    case .sessionBack, .sessionForward:
      let item = HistoryToolbarItem(identifier, menu: identifier == .sessionBack ? backMenu : forwardMenu, target: host)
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
      return pullDown(identifier, String(localized: .menuViewGroupBy), "rectangle.3.group", items: [project] + choiceItems(SidebarStyle.Grouping.self, action: #selector(SessionListCommands.groupSidebar(_:))))
    case .projectsSortBy:
      return pullDown(identifier, String(localized: .menuViewSortBy), "arrow.up.arrow.down", items: choiceItems(SidebarStyle.Order.self, action: #selector(SessionListCommands.sortSidebar(_:))))
    case .projectsPreview:
      return button(identifier, String(localized: .projectsToolbarPreview), "rectangle.bottomthird.inset.filled", #selector(ProjectsWindowController.togglePreview(_:)))
    case .search:
      let item = NSSearchToolbarItem(itemIdentifier: identifier)
      item.label = String(localized: .toolbarSearch)
      item.preferredWidthForSearchField = 200
      // The field searches on Return, and on clearing it.
      item.searchField.sendsWholeSearchString = true
      item.searchField.placeholderString = item.label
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
    // The app delegate takes it through the responder chain.
    NSMenuItem(title: String(localized: .projectsToolbarChooseFolder), action: #selector(AppActions.openProject(_:)), keyEquivalent: "")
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

  @objc private func searchChanged(_ sender: NSSearchField) { host.find(sender.stringValue) }

  @objc private func arrange(_ sender: NSSegmentedControl) { host.sidebar.arrange(arrangements[sender.selectedSegment]) }
}
