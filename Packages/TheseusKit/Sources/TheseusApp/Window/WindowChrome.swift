// The macOS 27 SDK declares NSItemBadge.indicator a static var, which Swift 6 refuses without @preconcurrency.
@preconcurrency import AppKit
import ConversationKit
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
  static let windowTitle = NSToolbarItem.Identifier("windowTitle")
  static let sessionBack = NSToolbarItem.Identifier("sessionBack")
  static let sessionForward = NSToolbarItem.Identifier("sessionForward")
  static let nextNeedingAttention = NSToolbarItem.Identifier("nextNeedingAttention")
  static let sidebarOrder = NSToolbarItem.Identifier("sidebarOrder")
  static let search = NSToolbarItem.Identifier("search")
  static let statusSessions = NSToolbarItem.Identifier("statusSessions")
  static let library = NSToolbarItem.Identifier("library")
  static let sidebarSeparator = NSToolbarItem.Identifier("sidebarSeparator")
  static let sidebarToggle = NSToolbarItem.Identifier("sidebarToggle")
}

/// A project window's toolbar and split view chrome. Every project window's toolbar shares one identifier, so AppKit keeps their
/// items in step and saves the order Customize Toolbar leaves. The breadcrumb stands in for the hidden window title, with Back and
/// Forward before it; the Project and Session breadcrumbs can join from Customize Toolbar. The toolbar runs the full width of the
/// window, with the sidebar below it and the sidebar toggle after the window buttons; a separator tracks the sidebar's divider so items
/// before it stay over the sidebar, the Library menu at its right edge. New Conversation and the sidebar's sort menu live in its bottom
/// bar and can join the toolbar from Customize Toolbar. The Viewer's items follow a separator that keeps them over the Viewer while it is open; the Viewer toggle follows at its right edge.
@MainActor
final class WindowChrome: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let contentItems: [NSToolbarItem.Identifier] = [.sessionBack, .sessionForward, .space, .nextNeedingAttention, .statusSessions, .flexibleSpace, .titleBreadcrumb, .flexibleSpace, .search, .bottomPanelToggle, .viewerTrackingSeparator, .viewerBack, .viewerForward, .viewerTabs, .viewerMarkdownSource, .viewerNewTab, .flexibleSpace, .viewerToggle]
  private static let defaultItems: [NSToolbarItem.Identifier] = [.sidebarToggle, .flexibleSpace, .library, .sidebarSeparator] + contentItems
  private unowned let window: NSWindow
  private let toolbar = NSToolbar(identifier: "ProjectWindowToolbar6")
  let breadcrumb = TitleBreadcrumb()
  let projectCrumb = TitleBreadcrumb(session: false)
  let sessionCrumb = TitleBreadcrumb(project: false)
  var crumbs: [TitleBreadcrumb] { [breadcrumb, projectCrumb, sessionCrumb] }
  let title = WindowTitle()
  private let context: WindowContext
  private var servers: WindowServers { context.servers }
  private unowned let split: ProjectSplitController
  private unowned let host: ProjectWindowController
  private let backMenu = NSMenu()
  private let forwardMenu = NSMenu()
  private lazy var search = SearchField(identifier: .search, host: host)
  private lazy var statusSessions = StatusSessionsItem(identifier: .statusSessions, context: context)

  init(window: NSWindow, split: ProjectSplitController, context: WindowContext, host: ProjectWindowController) {
    self.context = context
    self.split = split
    self.host = host
    self.window = window
    super.init()
    backMenu.delegate = self
    forwardMenu.delegate = self
    window.titleVisibility = .hidden
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    window.toolbar = toolbar
  }

  /// Focuses the toolbar's search field; false when the toolbar has none.
  func focusSearch() -> Bool {
    guard toolbar.isVisible, toolbar.items.contains(where: { $0 === search.item }) else { return false }

    search.item.beginSearchInteraction()
    return true
  }

  /// A long press on Back or Forward lists the conversations in that direction.
  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = context.navigator.historyItems(forward: menu === forwardMenu) }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    Self.defaultItems + [.newConversation, .uncommitted, .servers, .projectPicker, .sessionPicker, .windowTitle, .sidebarOrder, .space]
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
      return HistoryToolbarItem(itemIdentifier, menu: itemIdentifier == .sessionBack ? backMenu : forwardMenu, target: context.navigator)
    }

    if itemIdentifier == .sidebarSeparator {
      guard split.splitViewItems.count > 1 else { return nil }

      return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: split.splitView, dividerIndex: 0)
    }

    if itemIdentifier == .library { return libraryItem() }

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

    if itemIdentifier == .statusSessions { return flag ? statusSessions.item : StatusSessionsItem(identifier: itemIdentifier, context: context).item }

    if itemIdentifier == .sidebarOrder {
      let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
      let title = String(localized: .sidebarSortAndGroup)
      item.showsIndicator = false
      item.label = title
      item.toolTip = title
      item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: title)
      // Follows the project on screen, whose list the menu sorts.
      keepCurrent(item) { [weak split] item in
        guard let commands = split?.container?.sessions.commands else { return }

        item.menu = commands.sortMenu
      }
      return item
    }

    let buttons: [NSToolbarItem.Identifier: (String, String, Selector)] = [
      .newConversation: (String(localized: .Shared.conversationNew), "plus", #selector(ProjectWindowController.newConversation(_:))),
      // AppKit's own toggle only works in a full-height sidebar's toolbar section.
      .sidebarToggle: (String(localized: .toolbarSidebar), "sidebar.left", #selector(NSSplitViewController.toggleSidebar(_:))),
      .bottomPanelToggle: (String(localized: .toolbarBottomPanel), "rectangle.bottomthird.inset.filled", #selector(ProjectWindowController.toggleBottomPanel(_:))),
      .viewerToggle: (String(localized: .toolbarViewer), "inset.filled.righthalf.rectangle", #selector(Viewer.toggleViewer(_:)))
    ]
    guard let (title, symbol, action) = buttons[itemIdentifier] else { return nil }

    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    item.label = title
    item.toolTip = withShortcut(title, action)
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    return item
  }

  /// The Run symbol, green while any of the project's servers and tasks run, pulling down the Servers menu's items. A failure
  /// nobody has seen badges an indicator until this or the Servers menu opens. Hidden while the project has no launch.json or tasks.json.
  private func serversItem() -> NSToolbarItem {
    let item = NSMenuToolbarItem(itemIdentifier: .servers)
    let title = String(localized: .sidebarRun)
    item.label = title
    item.menu = NSMenu()
    item.menu.delegate = servers
    keepCurrent(item) { [weak servers] item in
      guard let servers else { return }

      let activity = servers.activity
      let image = NSImage(systemSymbolName: "play", accessibilityDescription: String(localized: .serverRunningCount(count: activity.runningCount)))
      item.image = activity.runningCount > 0 ? image?.withSymbolConfiguration(.init(paletteColors: [.systemGreen])) : image
      item.badge = activity.needsAttention ? .indicator : nil
      item.toolTip = activity.status ?? title
      item.isHidden = servers.offer == PreviewServers.Offer()
    }
    return item
  }

  /// The project's applets, then its artifacts, pulled down as a Dock folder's contents are: the button's icon is the first applet's,
  /// or the Library symbol while there are none.
  private func libraryItem() -> NSToolbarItem {
    let item = NSMenuToolbarItem(itemIdentifier: .library)
    let title = String(localized: .sidebarLibrary)
    item.label = title
    item.toolTip = title
    let files = context.services.files(in: context.project)
    keepCurrent(item) { [weak self] item in
      guard let self else { return }

      let found = files.libraryItems ?? []
      let applets = found.filter(\.isApplet)
      let icon = applets.first?.icon(points: 22).copy() as? NSImage
      icon?.accessibilityDescription = title
      item.image = icon ?? NSImage(systemSymbolName: SidebarKind.library.symbol, accessibilityDescription: title)
      item.menu = libraryMenu(applets: applets, artifacts: found.filter { !$0.isApplet })
    }
    return item
  }

  private func libraryMenu(applets: [Library.Item], artifacts: [Library.Item]) -> NSMenu {
    let menu = NSMenu()

    guard !applets.isEmpty || !artifacts.isEmpty else {
      menu.addItem(withTitle: String(localized: .libraryEmpty), action: nil, keyEquivalent: "").isEnabled = false
      return menu
    }

    for (title, listed) in [(String(localized: .sidebarApplets), applets), (String(localized: .sidebarArtifacts), artifacts)] where !listed.isEmpty {
      menu.addItem(.sectionHeader(title: title))

      for libraryItem in listed {
        let item = menu.addItem(withTitle: libraryItem.manifest.name, action: #selector(openLibraryItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = libraryItem.folder
        item.toolTip = displayPath(libraryItem.folder.path)
        item.showImage(libraryItem.icon(points: 16))
      }
    }

    return menu
  }

  @objc private func openLibraryItem(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    host.showLibraryItem(folder)
  }

  /// How many files under the project git has uncommitted changes to, which a press pulls down. Hidden while there are none, and in a
  /// project made by name alone.
  private func uncommittedItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .uncommitted)
    let button = PullDownButton(action: #selector(ProjectWindowController.showChangedFiles(_:)))
    button.bezelStyle = .toolbar
    button.imagePosition = .imageOnly
    item.view = button
    item.label = String(localized: .toolbarChangedFiles)
    keepCurrent(item) { [weak split] item in
      guard let files = split?.container?.files else { return }

      let count = files.git.paths.count
      let summary = count == 1 ? String(localized: .toolbarChangedFilesOne) : String(localized: .toolbarChangedFilesMany(count: count))
      item.isHidden = count == 0 || split?.state.isFolderless == true
      button.image = NSImage(systemSymbolName: "text.document", accessibilityDescription: summary)
      item.badge = .count(count)
      item.toolTip = summary
    }
    return item
  }

  /// Opens the next conversation waiting for input or unread. The symbol reflects the shared sidebar attention state.
  private func nextNeedingAttentionItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .nextNeedingAttention)
    let title = String(localized: .menuConversationNextNeedingAttention)
    item.label = title
    item.toolTip = withShortcut(title, #selector(SessionCommands.showNextNeedingAttention(_:)))
    item.target = host.sessionCommands
    item.action = #selector(SessionCommands.showNextNeedingAttention(_:))
    let attention = context.services.attention
    keepCurrent(item) { item in
      let counts = attention.counts

      if counts.needingAttention == 0 {
        item.image = NSImage(systemSymbolName: "tray", accessibilityDescription: title)
      } else {
        let palette = NSImage.SymbolConfiguration(paletteColors: [counts[.waiting] > 0 ? .systemOrange : .systemBlue, .labelColor])
        item.image = NSImage(systemSymbolName: "tray.badge", accessibilityDescription: title)?.withSymbolConfiguration(palette)
      }

      item.validate()
    }
    return item
  }
}

/// Back or Forward, enabled only while its target says there is somewhere to go, since an NSMenuToolbarItem stays enabled for its menu.
final class HistoryToolbarItem: NSMenuToolbarItem {
  /// Back for `.sessionBack`, else Forward, sending `goBack(_:)` or `goForward(_:)` to `target`, with `menu` on a long press.
  convenience init(_ identifier: NSToolbarItem.Identifier, menu: NSMenu, target: AnyObject) {
    let isBack = identifier == .sessionBack
    let title = String(localized: isBack ? .menuConversationBack : .menuConversationForward)
    let action = isBack ? #selector(ConversationNavigator.goBack(_:)) : #selector(ConversationNavigator.goForward(_:))
    self.init(itemIdentifier: identifier)
    label = title
    toolTip = withShortcut(title, action)
    image = NSImage(systemSymbolName: isBack ? "chevron.left" : "chevron.right", accessibilityDescription: title)
    showsIndicator = false
    self.menu = menu
    self.target = target
    self.action = action
  }

  override func validate() { isEnabled = (target as? NSToolbarItemValidation)?.validateToolbarItem(self) ?? true }
}
