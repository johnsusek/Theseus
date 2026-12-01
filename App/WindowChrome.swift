import AppKit

extension NSToolbarItem.Identifier {
  static let newConversation = NSToolbarItem.Identifier("newConversation")
  static let bottomPanelToggle = NSToolbarItem.Identifier("bottomPanelToggle")
  static let viewerToggle = NSToolbarItem.Identifier("viewerToggle")
  static let planUsage = NSToolbarItem.Identifier("planUsage")
  static let servers = NSToolbarItem.Identifier("servers")
  static let titleBreadcrumb = NSToolbarItem.Identifier("titleBreadcrumb")
  static let sidebarOrder = NSToolbarItem.Identifier("sidebarOrder")
  static let sidebarFilter = NSToolbarItem.Identifier("sidebarFilter")
}

/// A project window's toolbar and split view chrome. Every project window's toolbar shares one identifier, so AppKit keeps their
/// items in step and saves the order Customize Toolbar leaves. The breadcrumb, centered and fixed, stands in for the window title,
/// which shows only while the toolbar is hidden. The sidebar's section holds the system sidebar toggle; New Conversation and the
/// sidebar's sort and filter menus live in its bottom bar and can join the toolbar from Customize Toolbar.
@MainActor
final class WindowChrome: NSObject, NSToolbarDelegate {
  private static let defaultItems: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .titleBreadcrumb, .flexibleSpace, .planUsage, .servers, .bottomPanelToggle, .viewerToggle]
  private let toolbar = NSToolbar(identifier: "ProjectWindow")
  let breadcrumb = TitleBreadcrumb()
  private var visibility: NSKeyValueObservation?
  private let container: SidebarContainer
  private unowned let servers: WindowServers
  private let planMeter: @MainActor () -> PlanMeter

  /// `onToolbarChange` runs when the toolbar shows or hides, View > Hide Toolbar included.
  init(window: NSWindow, split: ProjectSplitController, servers: WindowServers, planMeter: @escaping @MainActor () -> PlanMeter, onToolbarChange: @escaping @MainActor () -> Void) {
    container = split.container
    self.servers = servers
    self.planMeter = planMeter
    super.init()
    visibility = toolbar.observe(\.isVisible) { _, _ in MainActor.assumeIsolated { onToolbarChange() } }
    toolbar.delegate = self
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    toolbar.centeredItemIdentifiers = [.titleBreadcrumb]
    window.toolbar = toolbar
    split.sidebarItem.allowsFullHeightLayout = true
    split.sidebarItem.automaticallyAdjustsSafeAreaInsets = false
    split.contentItem.automaticallyAdjustsSafeAreaInsets = false
    split.container.onKindChange = { [weak self] in self?.followKind() }
  }

  private func followKind() {
    for case let item as NSMenuToolbarItem in toolbar.items where item.itemIdentifier == .sidebarFilter { showFilter(item) }
  }

  /// The filter menu filters whichever list the sidebar shows. Its symbol fills while a filter is on.
  private func showFilter(_ item: NSMenuToolbarItem) {
    let state = container.filterState()
    item.label = state.menu.title
    item.toolTip = state.menu.title
    item.image = NSImage(systemSymbolName: state.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle", accessibilityDescription: state.menu.title)
    item.menu = state.menu
  }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems + [.newConversation, .sidebarOrder, .sidebarFilter, .space] }

  func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> { [.titleBreadcrumb] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    if itemIdentifier == .titleBreadcrumb {
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = breadcrumb
      item.paletteLabel = String(localized: .toolbarBreadcrumb)
      item.visibilityPriority = .high
      return item
    }

    if itemIdentifier == .servers { return serversItem() }

    if itemIdentifier == .planUsage { return planUsageItem() }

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
        item.menu = SidebarMenu.order.menu(.sidebar)
      }

      return item
    }

    let buttons: [NSToolbarItem.Identifier: (String, String, Selector)] = [
      .newConversation: (String(localized: .conversationNew), "plus", #selector(ProjectWindowController.newConversation(_:))),
      .bottomPanelToggle: (String(localized: .toolbarBottomPanel), "rectangle.bottomthird.inset.filled", #selector(ProjectWindowController.toggleBottomPanel(_:))),
      .viewerToggle: (String(localized: .toolbarViewer), "sidebar.right", #selector(Viewer.toggleViewer(_:)))
    ]
    guard let (title, symbol, action) = buttons[itemIdentifier] else { return nil }

    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    item.label = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    return item
  }

  /// How many of the project's launch.json servers run, which opens the servers popover. A failure nobody has seen puts a red
  /// warning in place of the dot until the popover or the Servers menu opens. Hidden while the project has no launch.json.
  private func serversItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .servers)
    let title = String(localized: .toolbarServers)
    item.label = title
    item.action = #selector(ProjectWindowController.showServers(_:))
    keepCurrent(item) { [unowned servers] item in
      let activity = servers.activity
      item.image = serverCountImage(activity, label: String(localized: .serverRunningCount(count: activity.runningCount)))
      item.toolTip = activity.status ?? title
      item.isHidden = servers.offer == PreviewServers.Offer()
    }
    return item
  }

  /// A ring filled as far as the fullest plan limit, orange or red when a limit warns. Its popover lists the limits. Hidden until a
  /// session has read them, and for an account without any.
  private func planUsageItem() -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: .planUsage)
    let title = String(localized: .toolbarPlanUsage)
    item.label = title
    item.action = #selector(ProjectWindowController.showPlanUsage(_:))
    keepCurrent(item) { [planMeter] item in
      let meter = planMeter()
      item.isHidden = meter.limits.isEmpty
      item.image = usageRing(meter.fraction, color: meter.level.color, label: meter.summary ?? title)
      item.toolTip = meter.summary ?? title
    }
    return item
  }
}

/// A ring over a faint track, filled clockwise from the top to `fraction`. Drawn when shown, so the colors follow the appearance.
@MainActor
func usageRing(_ fraction: Double, color: NSColor, label: String) -> NSImage {
  let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
    let width = 2.5
    let circle = rect.insetBy(dx: 1 + width / 2, dy: 1 + width / 2)
    let track = NSBezierPath(ovalIn: circle)
    let arc = NSBezierPath()
    track.lineWidth = width
    NSColor.tertiaryLabelColor.setStroke()
    track.stroke()

    guard fraction > 0 else { return true }

    arc.appendArc(withCenter: NSPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
    arc.lineWidth = width
    arc.lineCapStyle = .round
    color.setStroke()
    arc.stroke()
    return true
  }

  image.accessibilityDescription = label
  return image
}
