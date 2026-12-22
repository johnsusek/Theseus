import AppKit
import TheseusCore
import TheseusStorage

/// The Settings window: a sidebar of sections, Models then what Claude Code is configured with, beside the picked section's content.
/// The title names the section and the subtitle counts its items.
public final class SettingsWindowController: NSWindowController, NSMenuItemValidation, NSToolbarItemValidation {
  private let sidebar = SettingsSidebar()
  /// The picked section's content, filling the content item.
  private let body = NSViewController()
  private var contents: [SettingsSection: NSViewController] = [:]
  private var toolbar: SettingsToolbar?
  /// The toolbar field's text, which a section's list matches while it shows.
  private var search = ""
  /// Shows the Projects window with a section picked, for a Doctor problem about a launch configuration.
  private let showProjects: (ProjectsSection) -> Void
  /// The filter bars' picks, by section and control.
  private var filters: [String: [String: String]] = AppSettings.shared.read(.settingsFilters) ?? [:] {
    didSet { AppSettings.shared.write(filters, .settingsFilters) }
  }
  /// The sections picked, which Back and Forward move through, each with the row selected there.
  private lazy var navigator = PlaceNavigator<SettingsSection> { [unowned self] in pane(of: $0)?.rowTable.selectedId } title: { $0.title } show: { [unowned self] entry in
    sidebar.pick(entry.place)
    pane(of: entry.place)?.rowTable.select(id: entry.selection)
  }

  public init(services: AppServices, showProjects: @escaping (ProjectsSection) -> Void) {
    self.showProjects = showProjects
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)

    let split = NSSplitViewController()
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    let content = NSSplitViewItem(viewController: body)
    sidebarItem.minimumThickness = 200
    sidebarItem.maximumThickness = 280
    sidebarItem.canCollapse = false
    content.minimumThickness = 540
    split.addSplitViewItem(sidebarItem)
    split.addSplitViewItem(content)
    split.splitView.autosaveName = "SettingsPanels"
    body.view = NSView()
    window.contentMinSize = NSSize(width: 760, height: 460)
    window.toolbarStyle = .unified
    window.tabbingMode = .disallowed
    window.isRestorable = false
    window.isReleasedWhenClosed = false
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    toolbar = SettingsToolbar(window: window, host: self)
    window.center()
    // Not "Settings", which holds the frame of the fixed window this replaced.
    window.setFrameAutosaveName("SettingsWindow")

    for section in SettingsSection.allCases {
      let made = section.makeContent(services: services) { [unowned self] in showList($0) }
      contents[section] = made
      let filterBar = (made as? SectionPane)?.filterBar
      filterBar?.restore(filters[section.rawValue] ?? [:])
      filterBar?.onStore = { [unowned self] in filters[section.rawValue] = $0 }
    }

    sidebar.badge = { [unowned self] in pane(of: $0)?.badge }
    sidebar.onPick = { [unowned self] in
      navigator.visit(sidebar.section)
      showPick()
    }
    navigator.visit(sidebar.section)
    showPick()
    // The badges and the subtitle follow the panes' rows.
    keepCurrent(self) { controller in
      controller.sidebar.refreshCells()
      controller.showTitle()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SettingsWindowController is built in code") }

  private func pane(of section: SettingsSection) -> SectionPane? { contents[section] as? SectionPane }

  /// Models has no list to search.
  var canSearch: Bool { sidebar.section != .models }

  /// Shows the picked section's content in place of the last one's. A pane's view loads the first time it shows, and the pane matches
  /// the field's text.
  private func showPick() {
    guard let shown = contents[sidebar.section] else { return }

    if shown.parent == nil { body.embed(shown) }

    for other in contents.values where other.parent != nil { other.view.isHidden = other !== shown }

    pane(of: sidebar.section)?.find(search)
    pane(of: sidebar.section)?.didShow()
    showTitle()
    toolbar?.refresh()
  }

  private func showTitle() {
    window?.title = sidebar.section.title
    window?.subtitle = pane(of: sidebar.section)?.subtitle ?? ""
  }

  /// The toolbar field's text changed.
  func find(_ text: String) {
    search = text
    pane(of: sidebar.section)?.find(text)
  }

  /// Doctor's Show in List: a Settings section here, or a list of the Projects window.
  private func showList(_ list: DoctorList) {
    switch list {
    case .settings(let section): sidebar.pick(section)
    case .projects(let section): showProjects(section)
    }
  }

  /// Edit > Find > Find… focuses the toolbar's field.
  override public func performTextFinderAction(_ sender: Any?) {
    guard (sender as? NSMenuItem)?.tag == NSTextFinder.Action.showFindInterface.rawValue else { return }

    toolbar?.focusSearch()
  }

  // MARK: Back and Forward

  @objc func goBack(_ sender: Any?) { navigator.goBack() }

  @objc func goForward(_ sender: Any?) { navigator.goForward() }

  /// An item of the Back or Forward button's menu.
  @objc func goToPlace(_ sender: NSMenuItem) { navigator.go(to: sender.tag) }

  /// The places a press on Back or Forward lists, nearest first.
  func historyItems(forward: Bool) -> [NSMenuItem] { navigator.menuItems(forward: forward, target: self, action: #selector(goToPlace(_:))) }

  public func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
    switch item.action {
    case #selector(goBack(_:)): navigator.canGoBack
    case #selector(goForward(_:)): navigator.canGoForward
    default: true
    }
  }

  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(goBack(_:)): navigator.canGoBack
    case #selector(goForward(_:)): navigator.canGoForward
    case #selector(performTextFinderAction(_:)): menuItem.tag == NSTextFinder.Action.showFindInterface.rawValue && canSearch
    default: true
    }
  }
}
