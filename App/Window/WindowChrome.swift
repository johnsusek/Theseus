import AppKit

extension NSToolbarItem.Identifier {
  static let newConversation = NSToolbarItem.Identifier("newConversation")
  static let bottomPanelToggle = NSToolbarItem.Identifier("bottomPanelToggle")
  static let viewerToggle = NSToolbarItem.Identifier("viewerToggle")
  static let planUsage = NSToolbarItem.Identifier("planUsage")
  static let servers = NSToolbarItem.Identifier("servers")
  static let uncommitted = NSToolbarItem.Identifier("uncommitted")
  static let titleBreadcrumb = NSToolbarItem.Identifier("titleBreadcrumb")
  static let projectPicker = NSToolbarItem.Identifier("projectPicker")
  static let sessionPicker = NSToolbarItem.Identifier("sessionPicker")
  static let sessionBack = NSToolbarItem.Identifier("sessionBack")
  static let sessionForward = NSToolbarItem.Identifier("sessionForward")
  static let nextUnread = NSToolbarItem.Identifier("nextUnread")
  static let sidebarOrder = NSToolbarItem.Identifier("sidebarOrder")
  static let sidebarFilter = NSToolbarItem.Identifier("sidebarFilter")
  static let transcriptLevel = NSToolbarItem.Identifier("transcriptLevel")
  static let search = NSToolbarItem.Identifier("search")
}

/// A project window's toolbar and split view chrome. Every project window's toolbar shares one identifier, so AppKit keeps their
/// items in step and saves the order Customize Toolbar leaves. The breadcrumb, an ordinary item that starts at the content's left
/// edge, stands in for the window title, which shows only while the toolbar is hidden, with Back and Forward before it. The sidebar's section holds the system sidebar toggle, so the sidebar runs full
/// height; New Conversation and the sidebar's sort and filter menus live in its bottom
/// bar and can join the toolbar from Customize Toolbar. The Viewer's items follow a separator that keeps them over the Viewer while it is open; the Viewer toggle follows at its right edge.
/// A Scratch window's toolbar has its own identifier and items, and shows the window title.
@MainActor
final class WindowChrome: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let scratchItems: [NSToolbarItem.Identifier] = [.flexibleSpace, .planUsage, .transcriptLevel, .bottomPanelToggle, .viewerToggle]
  private static let defaultItems: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .sessionBack, .sessionForward, .nextUnread, .space, .titleBreadcrumb, .flexibleSpace, .search, .planUsage, .uncommitted, .servers, .transcriptLevel, .bottomPanelToggle, .viewerTrackingSeparator, .viewerNavigation, .viewerTabs, .viewerNewTab, .flexibleSpace, .viewerToggle]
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
  private var toolbarShown: NSKeyValueObservation?
  private lazy var search = SearchPopover(identifier: .search, host: host)

  init(window: NSWindow, split: ProjectSplitController, servers: WindowServers, host: ProjectWindowController) {
    self.servers = servers
    self.split = split
    self.host = host
    toolbar = NSToolbar(identifier: host.isScratch ? "ScratchWindowToolbar" : "ProjectWindowToolbar")
    super.init()
    backMenu.delegate = self
    forwardMenu.delegate = self
    toolbar.delegate = self
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    window.toolbar = toolbar

    if !host.isScratch {
      toolbarShown = toolbar.observe(\.isVisible, options: [.initial, .new]) { [weak window] toolbar, _ in
        MainActor.assumeIsolated { window?.titleVisibility = toolbar.isVisible ? .hidden : .visible }
      }
    }

    split.sidebarItem.allowsFullHeightLayout = true
    split.sidebarItem.automaticallyAdjustsSafeAreaInsets = false
    split.contentItem.automaticallyAdjustsSafeAreaInsets = false
  }

  /// The sessions filter menu. Its symbol fills while a filter is on.
  private func showFilter(_ item: NSMenuToolbarItem) {
    let state = split.container.filterState()
    item.label = state.menu.title
    item.toolTip = state.menu.title
    item.image = NSImage(systemSymbolName: state.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle", accessibilityDescription: state.menu.title)
    item.menu = state.menu
  }

  /// Edit > Find > Search All Projects: shows the toolbar and its search field when either is hidden, then types into the field.
  func focusSearch() {
    toolbar.isVisible = true

    if !toolbar.items.contains(where: { $0.itemIdentifier == .search }) {
      let after = toolbar.items.firstIndex { $0.itemIdentifier == .titleBreadcrumb }
      toolbar.insertItem(withItemIdentifier: .search, at: after.map { $0 + 1 } ?? toolbar.items.count)
    }

    search.focus()
  }

  /// A long press on Back or Forward lists the conversations in that direction.
  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = host.historyItems(forward: menu === forwardMenu) }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { host.isScratch ? Self.scratchItems : Self.defaultItems }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    if host.isScratch { return Self.scratchItems + [.search, .space] }

    return Self.defaultItems + [.newConversation, .projectPicker, .sessionPicker, .sidebarOrder, .sidebarFilter, .space]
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
      let title = String(localized: isBack ? .menuHistoryBack : .menuHistoryForward)
      let item = HistoryToolbarItem(itemIdentifier: itemIdentifier)
      item.label = title
      item.toolTip = title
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

    if itemIdentifier == .planUsage { return planUsageItem() }

    if itemIdentifier == .nextUnread { return nextUnreadItem() }

    if itemIdentifier == .transcriptLevel { return transcriptLevelItem() }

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
        item.menu = SidebarMenu.order.menu(split.container.commands)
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
    item.toolTip = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    return item
  }

  /// View > Transcript's levels as a pull-down.
  private func transcriptLevelItem() -> NSToolbarItem {
    let title = String(localized: .menuViewTranscript)
    let item = NSMenuToolbarItem(itemIdentifier: .transcriptLevel)
    let levels: [(LocalizedStringResource, TranscriptLevel)] = [(.menuViewTranscriptNormal, .normal), (.menuViewTranscriptVerbose, .verbose), (.menuViewTranscriptEverything, .everything)]
    item.label = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: "text.line.3.summary", accessibilityDescription: title)
    item.showsIndicator = false
    item.menu = NSMenu(title: title)
    // A pull-down hides its menu's first item as the title, so a blank one goes first to keep Normal showing.
    item.menu.addItem(NSMenuItem())

    for (name, level) in levels {
      let entry = item.menu.addItem(withTitle: String(localized: name), action: #selector(ProjectSplitController.showTranscriptLevel(_:)), keyEquivalent: "")
      entry.tag = level.rawValue
    }

    return item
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
      guard let split else { return }

      let count = split.uncommitted.paths.count
      let summary = count == 1 ? String(localized: .toolbarUncommittedOne) : String(localized: .toolbarUncommittedMany(count: count))
      item.isHidden = count == 0
      item.image = countImage(count, symbol: "text.document", label: summary)
      item.toolTip = summary
    }
    return item
  }

  /// Opens the next unread conversation. Validation sets its symbol, so it validates again whenever a session's read state changes.
  private func nextUnreadItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .nextUnread)
    let title = String(localized: .menuSessionNextUnread)
    item.label = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: "tray", accessibilityDescription: title)
    item.target = host
    item.action = #selector(ProjectWindowController.showNextUnread(_:))
    keepCurrent(item) { [weak host] item in
      guard let host else { return }

      _ = host.app.workspace.projects.map { $0.sessions.map(\.isUnread) }
      item.validate()
    }
    return item
  }

  /// The plan limits drawn by `planGauge`; its popover lists them. Hidden until a session has read them, and for an account without any.
  private func planUsageItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .planUsage)
    let title = String(localized: .toolbarPlanUsage)
    item.label = title
    item.action = #selector(ProjectWindowController.showPlanUsage(_:))
    keepCurrent(item) { [weak host] item in
      guard let host else { return }

      let meter = host.planMeter
      item.isHidden = meter.limits.isEmpty
      item.image = planGauge(meter, label: meter.summary ?? title)
      item.toolTip = meter.summary ?? title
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
