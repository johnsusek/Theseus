import AppKit

extension NSToolbarItem.Identifier {
  static let newConversation = NSToolbarItem.Identifier("newConversation")
  static let sidebarOrder = NSToolbarItem.Identifier("sidebarOrder")
  static let sidebarMessageAge = NSToolbarItem.Identifier("sidebarMessageAge")
  static let sidebarToggle = NSToolbarItem.Identifier("sidebarToggle")
  static let runControl = NSToolbarItem.Identifier("runControl")
  static let controlActivity = NSToolbarItem.Identifier("controlActivity")
  static let projectMenu = NSToolbarItem.Identifier("projectMenu")
}

/// A project window's toolbar and split view chrome. Every project window's toolbar shares one identifier, so AppKit keeps their
/// items in step and saves the order Customize Toolbar leaves.
@MainActor
final class WindowChrome: NSObject, NSToolbarDelegate, NSMenuDelegate {
  private static let defaultItems: [NSToolbarItem.Identifier] = [.sidebarToggle, .flexibleSpace, .sidebarOrder, .sidebarMessageAge, .newConversation, .sidebarTrackingSeparator, .projectMenu, .flexibleSpace, .controlActivity, .runControl]
  private static let sidebarMenus: [NSToolbarItem.Identifier: SidebarMenu] = [.sidebarOrder: .order, .sidebarMessageAge: .messageAge]
  private let toolbar = NSToolbar(identifier: "Project")
  private var visibility: NSKeyValueObservation?
  private var optionObserver: NSObjectProtocol?
  private var sidebarCollapse: NSKeyValueObservation?
  private let sidebarItem: NSSplitViewItem
  private unowned let controls: WindowControls
  /// The window's project name, and whether another project has a session that needs input.
  private let projectStatus: @MainActor () -> (name: String, othersWaiting: Bool)
  private let fillProjectMenu: @MainActor (NSMenu) -> Void
  private let onToolbarChange: @MainActor () -> Void

  /// `onToolbarChange` runs when the toolbar shows or hides, View > Hide Toolbar included, and when customizing adds or removes the
  /// project menu.
  init(window: NSWindow, split: ProjectSplitController, controls: WindowControls, projectStatus: @escaping @MainActor () -> (name: String, othersWaiting: Bool), fillProjectMenu: @escaping @MainActor (NSMenu) -> Void, onToolbarChange: @escaping @MainActor () -> Void) {
    sidebarItem = split.sidebarItem
    self.controls = controls
    self.projectStatus = projectStatus
    self.fillProjectMenu = fillProjectMenu
    self.onToolbarChange = onToolbarChange
    super.init()
    visibility = toolbar.observe(\.isVisible) { _, _ in MainActor.assumeIsolated { onToolbarChange() } }
    toolbar.delegate = self
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    window.toolbar = toolbar
    ToolbarOption.apply(to: window)
    optionObserver = NotificationCenter.default.addObserver(forName: ToolbarOption.changed, object: nil, queue: .main) { [weak window] _ in MainActor.assumeIsolated { window.map(ToolbarOption.apply) } }
    split.sidebarItem.allowsFullHeightLayout = true
    split.sidebarItem.automaticallyAdjustsSafeAreaInsets = false
    split.contentItem.automaticallyAdjustsSafeAreaInsets = false
    sidebarCollapse = split.sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in MainActor.assumeIsolated { self?.followSidebar() } }
  }

  /// The sidebar's sort and message-age menus show only while the sidebar does.
  private func followSidebar() {
    for item in toolbar.items where Self.sidebarMenus[item.itemIdentifier] != nil { item.isHidden = sidebarItem.isCollapsed }
  }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems + [.flexibleSpace, .space] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    if itemIdentifier == .projectMenu { return projectItem() }

    if let kind = Self.sidebarMenus[itemIdentifier] {
      let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
      item.label = kind.title
      item.toolTip = kind.title
      item.showsIndicator = false
      item.menu = kind.menu
      keepCurrent(item) { $0.image = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: kind.title) }
      item.isHidden = sidebarItem.isCollapsed
      return item
    }

    if itemIdentifier == .runControl { return runItem() }

    if itemIdentifier == .controlActivity { return activityItem() }

    // Our own sidebar toggle, because AppKit's system one keeps its border.
    let buttons: [NSToolbarItem.Identifier: (String, String, Selector)] = [
      .newConversation: (String(localized: .conversationNew), "plus.circle", #selector(ProjectWindowController.newConversation(_:))),
      .sidebarToggle: (String(localized: .toolbarSidebar), "sidebar.left", #selector(NSSplitViewController.toggleSidebar(_:)))
    ]
    guard let (title, symbol, action) = buttons[itemIdentifier] else { return nil }

    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    item.label = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    item.visibilityPriority = .high
    return item
  }

  /// A click runs the last control again and the arrow lists them all. Hidden while the project has no controls.
  private func runItem() -> NSToolbarItem {
    let item = NSMenuToolbarItem(itemIdentifier: .runControl)
    var shown: WindowControls.MenuState?
    item.label = String(localized: .toolbarRun)
    item.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: String(localized: .toolbarRun))
    item.target = controls
    item.action = #selector(WindowControls.runLastControl(_:))
    item.visibilityPriority = .high
    keepCurrent(item) { [unowned controls] item in
      let state = controls.menuState
      guard state != shown else { return }

      shown = state
      item.menu.items = controls.menuItems(state, forMenuBar: false)
      item.toolTip = state.last.map { String(localized: .toolbarRunNamed(control: $0.title)) } ?? String(localized: .toolbarRun)
      item.isHidden = state.controls.isEmpty && state.problem == nil
    }
    return item
  }

  /// Shows while a control runs or a failure waits to be seen, with the number running as its badge.
  private func activityItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .controlActivity)
    item.label = String(localized: .toolbarActivity)
    item.toolTip = String(localized: .toolbarActivity)
    item.target = controls
    item.action = #selector(WindowControls.showActivity(_:))
    item.visibilityPriority = .high
    keepCurrent(item) { [unowned controls] item in
      let activity = controls.activity
      let symbol = activity.needsAttention ? "exclamationmark.triangle.fill" : "waveform.path.ecg"
      let image = NSImage(systemSymbolName: symbol, accessibilityDescription: String(localized: .toolbarActivity))

      item.image = activity.needsAttention ? image?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) : image
      item.badge = activity.runningCount > 0 ? .count(activity.runningCount) : nil
      item.isHidden = activity.entries.isEmpty
    }
    return item
  }

  /// The window's project, at the leading edge of the content toolbar before the title, with the Needs Input mark while another
  /// project needs input. Its menu lists the projects when it opens.
  private func projectItem() -> NSToolbarItem {
    let item = NSMenuToolbarItem(itemIdentifier: .projectMenu)
    item.label = String(localized: .toolbarProject)
    item.paletteLabel = String(localized: .toolbarProject)
    item.isNavigational = true
    item.visibilityPriority = .high
    item.menu = NSMenu(title: String(localized: .toolbarProject))
    item.menu.delegate = self
    keepCurrent(item) { [projectStatus] item in
      let status = projectStatus()
      item.title = status.name
      item.image = status.othersWaiting ? statusStrip([.waiting], slots: 1) : nil
      item.toolTip = String(localized: status.othersWaiting ? .toolbarSwitchProjectWaiting : .toolbarSwitchProject)
    }
    return item
  }

  func menuNeedsUpdate(_ menu: NSMenu) { fillProjectMenu(menu) }

  /// The item joins the toolbar after this runs, so the title follows on the next pass.
  func toolbarWillAddItem(_ notification: Notification) {
    guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }

    ToolbarOption.style(item)

    if item.itemIdentifier == .projectMenu { Task { @MainActor in onToolbarChange() } }
  }

  func toolbarDidRemoveItem(_ notification: Notification) {
    guard (notification.userInfo?["item"] as? NSToolbarItem)?.itemIdentifier == .projectMenu else { return }

    onToolbarChange()
  }
}
