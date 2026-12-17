// The macOS 27 SDK declares NSItemBadge.indicator a static var, which Swift 6 refuses without @preconcurrency.
@preconcurrency import AppKit
import TheseusCore

extension NSToolbarItem.Identifier {
  static let newConversation = NSToolbarItem.Identifier("newConversation")
  static let bottomPanelToggle = NSToolbarItem.Identifier("bottomPanelToggle")
  static let viewerToggle = NSToolbarItem.Identifier("viewerToggle")
  static let activityToggle = NSToolbarItem.Identifier("activityToggle")
  static let servers = NSToolbarItem.Identifier("servers")
  static let uncommitted = NSToolbarItem.Identifier("uncommitted")
  static let titleBreadcrumb = NSToolbarItem.Identifier("titleBreadcrumb")
  static let projectPicker = NSToolbarItem.Identifier("projectPicker")
  static let sessionPicker = NSToolbarItem.Identifier("sessionPicker")
  static let windowTitle = NSToolbarItem.Identifier("windowTitle")
  static let sessionBack = NSToolbarItem.Identifier("sessionBack")
  static let sessionForward = NSToolbarItem.Identifier("sessionForward")
  static let nextNeedingAttention = NSToolbarItem.Identifier("nextNeedingAttention")
  static let sidebarOrder = NSToolbarItem.Identifier("sidebarOrder")
  static let search = NSToolbarItem.Identifier("search")
  static let statusSessions = NSToolbarItem.Identifier("statusSessions")
  static let sidebarSeparator = NSToolbarItem.Identifier("sidebarSeparator")
  static let sidebarToggle = NSToolbarItem.Identifier("sidebarToggle")
}

/// A project window's toolbar and split view chrome. Every project window's toolbar shares one identifier, so AppKit keeps their
/// items in step and saves the order Customize Toolbar leaves, one order for each View > Full-Height Sidebar layout. The breadcrumb
/// stands in for the hidden window title, with Back and Forward before it; the Project and Session breadcrumbs can join from Customize
/// Toolbar. A full-height sidebar's toolbar section holds the system sidebar toggle. Otherwise the toolbar runs the full width of the
/// window, with the sidebar below it and the sidebar toggle after the window buttons; a separator tracks the sidebar's divider so items
/// before it stay over the sidebar. New Conversation and the sidebar's sort menu live in its bottom
/// bar and can join the toolbar from Customize Toolbar. The Viewer's items follow a separator that keeps them over the Viewer while it is open; the Viewer toggle follows at its right edge.
@MainActor
final class WindowChrome: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let contentItems: [NSToolbarItem.Identifier] = [.sessionBack, .sessionForward, .nextNeedingAttention, .statusSessions, .flexibleSpace, .titleBreadcrumb, .flexibleSpace, .search, .bottomPanelToggle, .activityToggle, .viewerTrackingSeparator, .viewerBack, .viewerForward, .viewerTabs, .viewerMarkdownSource, .viewerNextUnsaved, .viewerNewTab, .flexibleSpace, .viewerToggle]
  private var defaultItems: [NSToolbarItem.Identifier] {
    ProjectSplitController.hasFullHeightSidebar ? [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator] + Self.contentItems : [.sidebarToggle, .sidebarSeparator] + Self.contentItems
  }
  private unowned let window: NSWindow
  private var toolbar = NSToolbar()
  let breadcrumb = TitleBreadcrumb()
  let projectCrumb = TitleBreadcrumb(session: false)
  let sessionCrumb = TitleBreadcrumb(project: false)
  var crumbs: [TitleBreadcrumb] { [breadcrumb, projectCrumb, sessionCrumb] }
  let title = WindowTitle()
  private unowned let servers: WindowServers
  private unowned let split: ProjectSplitController
  private unowned let host: ProjectWindowController
  private let backMenu = NSMenu()
  private let forwardMenu = NSMenu()
  private lazy var search = SearchField(identifier: .search, host: host)
  private lazy var statusSessions = StatusSessionsItem(identifier: .statusSessions, host: host)
  private weak var viewerToggle: NSToolbarItem?

  init(window: NSWindow, split: ProjectSplitController, servers: WindowServers, host: ProjectWindowController) {
    self.servers = servers
    self.split = split
    self.host = host
    self.window = window
    super.init()
    backMenu.delegate = self
    forwardMenu.delegate = self
    window.titleVisibility = .hidden
    installToolbar()
  }

  /// Builds the toolbar for the current View > Full-Height Sidebar layout.
  func installToolbar() {
    window.toolbar = nil
    toolbar = NSToolbar(identifier: ProjectSplitController.hasFullHeightSidebar ? "ProjectToolbar" : "ProjectWindowToolbar")
    toolbar.delegate = self
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    window.toolbar = toolbar
  }

  /// A long press on Back or Forward lists the conversations in that direction.
  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = host.historyItems(forward: menu === forwardMenu) }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { defaultItems }

  /// AppKit builds the sidebar button, so its tooltip gains the shortcut here.
  func toolbarWillAddItem(_ notification: Notification) {
    guard let item = notification.userInfo?["item"] as? NSToolbarItem, item.itemIdentifier == .toggleSidebar else { return }

    item.toolTip = withShortcut(item.toolTip ?? item.label, #selector(NSSplitViewController.toggleSidebar(_:)))
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    defaultItems + [.newConversation, .uncommitted, .servers, .projectPicker, .sessionPicker, .windowTitle, .sidebarOrder, .space]
  }

  private var viewerToolbar: ViewerToolbar { split.slot.viewerSplit.panel.toolbar }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    let crumbItems: [NSToolbarItem.Identifier: (TitleBreadcrumb, String)] = [
      .titleBreadcrumb: (breadcrumb, String(localized: .toolbarBreadcrumb)),
      .projectPicker: (projectCrumb, String(localized: .toolbarProject)),
      .sessionPicker: (sessionCrumb, String(localized: .toolbarSession))
    ]

    if let (crumb, title) = crumbItems[itemIdentifier] {
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = crumb
      item.paletteLabel = title
      item.visibilityPriority = .high

      if itemIdentifier == .projectPicker {
        item.minSize = NSSize(width: 120, height: 28)
        item.maxSize = NSSize(width: 10_000, height: 28)
      }

      return item
    }

    if itemIdentifier == .windowTitle {
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = title
      item.isBordered = false
      item.paletteLabel = String(localized: .toolbarWindowTitle)
      item.visibilityPriority = .high
      return item
    }

    if itemIdentifier == .sessionBack || itemIdentifier == .sessionForward {
      let isBack = itemIdentifier == .sessionBack
      let title = String(localized: isBack ? .menuConversationBack : .menuConversationForward)
      let item = HistoryToolbarItem(itemIdentifier: itemIdentifier)
      item.label = title
      item.toolTip = withShortcut(title, isBack ? #selector(ProjectWindowController.goBack(_:)) : #selector(ProjectWindowController.goForward(_:)))
      item.image = NSImage(systemSymbolName: isBack ? "chevron.left" : "chevron.right", accessibilityDescription: title)
      item.showsIndicator = false
      item.menu = isBack ? backMenu : forwardMenu
      item.target = host
      item.action = isBack ? #selector(ProjectWindowController.goBack(_:)) : #selector(ProjectWindowController.goForward(_:))
      return item
    }

    if itemIdentifier == .sidebarSeparator {
      guard split.splitViewItems.count > 1 else { return nil }

      return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: split.splitView, dividerIndex: 0)
    }

    if itemIdentifier == .viewerTrackingSeparator {
      let item = NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: split.slot.viewerSplit.splitView, dividerIndex: 0)

      if flag { viewerToolbar.separator = item }

      return item
    }

    if let item = viewerToolbar.item(itemIdentifier, forToolbar: flag) { return item }

    if itemIdentifier == .search {
      guard flag else {
        let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
        item.label = String(localized: .toolbarSearch)
        return item
      }

      return search.item
    }

    if itemIdentifier == .servers { return serversItem() }

    if itemIdentifier == .uncommitted { return uncommittedItem() }

    if itemIdentifier == .nextNeedingAttention { return nextNeedingAttentionItem() }

    if itemIdentifier == .statusSessions { return flag ? statusSessions.item : StatusSessionsItem(identifier: itemIdentifier, host: host).item }

    if itemIdentifier == .sidebarOrder {
      let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
      let title = String(localized: .sidebarSortAndGroup)
      item.showsIndicator = false
      item.label = title
      item.toolTip = title
      item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: title)
      // Follows the project on screen, whose list the menu sorts.
      keepCurrent(item) { [weak split] item in
        guard let commands = split?.container?.commands else { return }

        item.menu = SidebarMenu.order.menu(commands)
      }
      return item
    }

    let buttons: [NSToolbarItem.Identifier: (String, String, Selector)] = [
      .newConversation: (String(localized: .conversationNew), "plus", #selector(ProjectWindowController.newConversation(_:))),
      // AppKit's own toggle only works in a full-height sidebar's toolbar section.
      .sidebarToggle: (String(localized: .toolbarSidebar), "sidebar.left", #selector(NSSplitViewController.toggleSidebar(_:))),
      .bottomPanelToggle: (String(localized: .toolbarBottomPanel), "rectangle.bottomthird.inset.filled", #selector(ProjectWindowController.toggleBottomPanel(_:))),
      .activityToggle: (String(localized: .toolbarActivity), "list.bullet.rectangle", #selector(ProjectWindowController.toggleActivity(_:))),
      .viewerToggle: (String(localized: .toolbarViewer), "inset.filled.righthalf.rectangle", #selector(Viewer.toggleViewer(_:)))
    ]
    guard let (title, symbol, action) = buttons[itemIdentifier] else { return nil }

    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    item.label = title
    item.toolTip = withShortcut(title, action)
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action

    if itemIdentifier == .viewerToggle, flag {
      viewerToggle = item
      showViewerLayout()
    }

    return item
  }

  /// The Viewer toggle shows the layout it opens in: at the conversation's right or above it, and the other one while Option is
  /// held, since an Option-click swaps them.
  func showViewerLayout() {
    guard let viewerToggle else { return }

    let swaps = NSEvent.modifierFlags.contains(.option) && host.window?.isMainWindow == true
    let isStacked = host.stacksViewer != swaps
    viewerToggle.image = NSImage(systemSymbolName: isStacked ? "inset.filled.tophalf.rectangle" : "inset.filled.righthalf.rectangle", accessibilityDescription: viewerToggle.label)
  }

  /// How many of the project's servers and tasks run, badged on the Run symbol, pulling down the Servers menu's items. A failure
  /// nobody has seen badges an indicator in place of the count until this or the Servers menu opens. Hidden while the project has no launch.json or tasks.json.
  private func serversItem() -> NSToolbarItem {
    let item = NSMenuToolbarItem(itemIdentifier: .servers)
    let title = String(localized: .sidebarRun)
    item.label = title
    item.menu = NSMenu()
    item.menu.delegate = servers
    keepCurrent(item) { [weak servers] item in
      guard let servers else { return }

      let activity = servers.activity
      item.image = NSImage(systemSymbolName: "play", accessibilityDescription: String(localized: .serverRunningCount(count: activity.runningCount)))

      if activity.needsAttention {
        item.badge = .indicator
      } else {
        item.badge = activity.runningCount > 0 ? .count(activity.runningCount) : nil
      }

      item.toolTip = activity.status ?? title
      item.isHidden = servers.offer == PreviewServers.Offer()
    }
    return item
  }

  /// How many files under the project git has uncommitted changes to, which shows them in the sidebar's files. Hidden while there are none.
  private func uncommittedItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .uncommitted)
    item.label = String(localized: .toolbarUncommitted)
    item.action = #selector(ProjectSplitController.showUncommitted(_:))
    keepCurrent(item) { [weak split] item in
      guard let files = split?.container?.files else { return }

      let count = files.git.paths.count
      let summary = count == 1 ? String(localized: .toolbarUncommittedOne) : String(localized: .toolbarUncommittedMany(count: count))
      item.isHidden = count == 0
      item.image = NSImage(systemSymbolName: "text.document", accessibilityDescription: summary)
      item.badge = .count(count)
      item.toolTip = summary
    }
    return item
  }

  /// Opens the next conversation waiting for input or unread. Validation sets its symbol, so it validates again whenever a session's
  /// read or waiting state changes.
  private func nextNeedingAttentionItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .nextNeedingAttention)
    let title = String(localized: .menuConversationNextNeedingAttention)
    item.label = title
    item.toolTip = withShortcut(title, #selector(ProjectWindowController.showNextNeedingAttention(_:)))
    item.image = NSImage(systemSymbolName: "tray", accessibilityDescription: title)
    item.target = host
    item.action = #selector(ProjectWindowController.showNextNeedingAttention(_:))
    keepCurrent(item) { [weak host] item in
      guard let host else { return }

      _ = WindowOrder.shared.revision
      let listed = NSApp.orderedWindows.compactMap { $0.windowController as? ProjectWindowController }.map(\.listedSessions)
      let hasNext = listed.contains { $0.contains { $0.activityState == .waiting || $0.isUnread } }
      let waiting = listed.contains { $0.contains { $0.activityState == .waiting } }
      host.attention = (hasNext, waiting)
      item.validate()
    }
    return item
  }
}

/// Back or Forward, enabled only while its target says there is somewhere to go, since an NSMenuToolbarItem stays enabled for its menu.
final class HistoryToolbarItem: NSMenuToolbarItem {
  override func validate() { isEnabled = (target as? NSToolbarItemValidation)?.validateToolbarItem(self) ?? true }
}
