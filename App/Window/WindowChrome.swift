import AppKit
import TheseusCore

extension NSToolbarItem.Identifier {
  static let newConversation = NSToolbarItem.Identifier("newConversation")
  static let bottomPanelToggle = NSToolbarItem.Identifier("bottomPanelToggle")
  static let viewerToggle = NSToolbarItem.Identifier("viewerToggle")
  static let servers = NSToolbarItem.Identifier("servers")
  static let uncommitted = NSToolbarItem.Identifier("uncommitted")
  static let titleBreadcrumb = NSToolbarItem.Identifier("titleBreadcrumb")
  static let projectPicker = NSToolbarItem.Identifier("projectPicker")
  static let sessionPicker = NSToolbarItem.Identifier("sessionPicker")
  static let sessionBack = NSToolbarItem.Identifier("sessionBack")
  static let sessionForward = NSToolbarItem.Identifier("sessionForward")
  static let nextNeedingAttention = NSToolbarItem.Identifier("nextNeedingAttention")
  static let sidebarOrder = NSToolbarItem.Identifier("sidebarOrder")
  static let sidebarFilter = NSToolbarItem.Identifier("sidebarFilter")
  static let search = NSToolbarItem.Identifier("search")
  static let statusSessions = NSToolbarItem.Identifier("statusSessions")
}

/// A project window's toolbar and split view chrome. Every project window's toolbar shares one identifier, so AppKit keeps their
/// items in step and saves the order Customize Toolbar leaves. The breadcrumb, an ordinary item that starts at the content's left
/// edge, stands in for the hidden window title, with Back and Forward before it; the Project and Session breadcrumbs can join from Customize Toolbar. The sidebar's section holds the system sidebar toggle, so the sidebar runs full
/// height; New Conversation and the sidebar's sort and filter menus live in its bottom
/// bar and can join the toolbar from Customize Toolbar. The Viewer's items follow a separator that keeps them over the Viewer while it is open; the Viewer toggle follows at its right edge.
@MainActor
final class WindowChrome: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let defaultItems: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .sessionBack, .sessionForward, .nextNeedingAttention, .statusSessions, .space, .titleBreadcrumb, .flexibleSpace, .search, .bottomPanelToggle, .viewerTrackingSeparator, .viewerBack, .viewerForward, .viewerTabs, .viewerMarkdownSource, .viewerNextUnsaved, .viewerNewTab, .flexibleSpace, .viewerToggle]
  private let toolbar: NSToolbar
  let breadcrumb = TitleBreadcrumb()
  let projectCrumb = TitleBreadcrumb(session: false)
  let sessionCrumb = TitleBreadcrumb(project: false)
  var crumbs: [TitleBreadcrumb] { [breadcrumb, projectCrumb, sessionCrumb] }
  private unowned let servers: WindowServers
  private unowned let split: ProjectSplitController
  private unowned let host: ProjectWindowController
  private let backMenu = NSMenu()
  private let forwardMenu = NSMenu()
  private lazy var search = SearchPopover(identifier: .search, host: host)
  private lazy var statusSessions = StatusSessionsItem(identifier: .statusSessions, host: host)
  private weak var viewerToggle: NSToolbarItem?

  init(window: NSWindow, split: ProjectSplitController, servers: WindowServers, host: ProjectWindowController) {
    self.servers = servers
    self.split = split
    self.host = host
    toolbar = NSToolbar(identifier: "ProjectToolbar")
    super.init()
    backMenu.delegate = self
    forwardMenu.delegate = self
    toolbar.delegate = self
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    window.toolbar = toolbar
    window.titleVisibility = .hidden
  }

  /// The sessions filter menu. Its symbol fills while a filter is on.
  private func showFilter(_ item: NSMenuToolbarItem) {
    guard let state = split.container?.filterState() else { return }

    item.label = state.menu.title
    item.toolTip = state.menu.title
    item.image = NSImage(systemSymbolName: state.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle", accessibilityDescription: state.menu.title)
    item.menu = state.menu
  }

  /// Edit > Find > Search All Projects: shows the toolbar and its search field when either is hidden, then types into the field.
  func focusSearch() {
    toolbar.isVisible = true

    if !toolbar.items.contains(where: { $0.itemIdentifier == .search }) {
      toolbar.insertItem(withItemIdentifier: .search, at: toolbar.items.count)
    }

    search.focus()
  }

  /// A long press on Back or Forward lists the conversations in that direction.
  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = host.historyItems(forward: menu === forwardMenu) }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

  /// AppKit builds the sidebar button, so its tooltip gains the shortcut here.
  func toolbarWillAddItem(_ notification: Notification) {
    guard let item = notification.userInfo?["item"] as? NSToolbarItem, item.itemIdentifier == .toggleSidebar else { return }

    item.toolTip = withShortcut(item.toolTip ?? item.label, #selector(NSSplitViewController.toggleSidebar(_:)))
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    Self.defaultItems + [.newConversation, .uncommitted, .servers, .projectPicker, .sessionPicker, .sidebarOrder, .sidebarFilter, .space]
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

    if itemIdentifier == .sidebarOrder || itemIdentifier == .sidebarFilter {
      let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
      item.showsIndicator = false

      if itemIdentifier == .sidebarFilter {
        keepCurrent(item) { [weak self] in self?.showFilter($0) }
      } else {
        let title = String(localized: .sidebarSortAndGroup)
        item.label = title
        item.toolTip = title
        item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: title)
        // Follows the project on screen, whose list the menu sorts.
        keepCurrent(item) { [weak split] item in
          guard let commands = split?.container?.commands else { return }

          item.menu = SidebarMenu.order.menu(commands)
        }
      }

      return item
    }

    let buttons: [NSToolbarItem.Identifier: (String, String, Selector)] = [
      .newConversation: (String(localized: .conversationNew), "plus", #selector(ProjectWindowController.newConversation(_:))),
      .bottomPanelToggle: (String(localized: .toolbarBottomPanel), "rectangle.bottomthird.inset.filled", #selector(ProjectWindowController.toggleBottomPanel(_:))),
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

  /// How many of the project's launch.json servers run, which opens the servers popover. A failure nobody has seen puts a red
  /// warning in place of the dot until the popover or the Servers menu opens. Hidden while the project has no launch.json.
  private func serversItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .servers)
    let title = String(localized: .toolbarServers)
    item.label = title
    item.action = #selector(ProjectWindowController.showServers(_:))
    keepCurrent(item) { [weak servers] item in
      guard let servers else { return }

      let activity = servers.activity
      item.image = serverCountImage(activity, label: String(localized: .serverRunningCount(count: activity.runningCount)))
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
      item.image = countImage(count, symbol: "text.document", label: summary)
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

      _ = host.app.workspace.projects.map { $0.sessions.map { ($0.isUnread, $0.activityState) } }
      item.validate()
    }
    return item
  }
}

/// `symbol` followed by `count`.
@MainActor
func countImage(_ count: Int, symbol name: String, label: String) -> NSImage {
  let text = "\(count)" as NSString
  let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
  let textSize = text.size(withAttributes: [.font: font])
  let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular).applying(.init(paletteColors: [.labelColor])))
  let symbolSize = symbol?.size ?? .zero
  let size = NSSize(width: ceil(symbolSize.width + 4 + textSize.width), height: 18)

  let image = NSImage(size: size, flipped: false) { rect in
    symbol?.draw(in: NSRect(x: 0, y: (rect.height - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height))
    text.draw(at: NSPoint(x: symbolSize.width + 4, y: (rect.height - textSize.height) / 2), withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
    return true
  }

  image.accessibilityDescription = label
  return image
}

/// Back or Forward, enabled only while its target says there is somewhere to go, since an NSMenuToolbarItem stays enabled for its menu.
final class HistoryToolbarItem: NSMenuToolbarItem {
  override func validate() { isEnabled = (target as? NSToolbarItemValidation)?.validateToolbarItem(self) ?? true }
}
