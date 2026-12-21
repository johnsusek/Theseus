import AppKit
import Foundation
import Testing

/// A split in the order ProjectSplitController's `viewDidLoad` sets it up: the shared autosave name, then the window's own sidebar flag.
@MainActor
final class AutosavedSplit: NSSplitViewController {
  let sidebar = NSSplitViewItem(sidebarWithViewController: AutosavedSplit.pane())
  private let name: String
  /// Nil leaves the sidebar as the autosave restores it.
  private let shows: Bool?

  static func pane() -> NSViewController {
    let controller = NSViewController()
    controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 600))
    return controller
  }

  init(name: String, shows: Bool?) {
    self.name = name
    self.shows = shows
    super.init(nibName: nil, bundle: nil)
    sidebar.canCollapseFromWindowResize = false
    addSplitViewItem(sidebar)
    addSplitViewItem(NSSplitViewItem(viewController: Self.pane()))
  }

  required init?(coder: NSCoder) { fatalError("AutosavedSplit is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.autosaveName = name

    if let shows { sidebar.isCollapsed = !shows }
  }
}

/// Every project window's split shares one autosave name, which also stores whether the sidebar was collapsed; the window's own flag wins.
@MainActor
struct SidebarAutosaveTests {
  /// Opens a split under an autosave seeded with the sidebar `collapsed`, and returns whether its sidebar ends up collapsed once laid out.
  func opened(shows: Bool?, seededCollapsed collapsed: Bool) async -> Bool {
    let name = "SidebarAutosaveTests \(UUID().uuidString)"
    let key = "NSSplitView Subview Frames \(name)"
    // Each entry is x, y, width, height, collapsed, hidden.
    UserDefaults.standard.set(["0.000000, 0.000000, 250.000000, 600.000000, \(collapsed ? "YES" : "NO"), NO", "251.000000, 0.000000, 689.000000, 600.000000, NO, NO"], forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }

    let split = AutosavedSplit(name: name, shows: shows)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = split
    split.view.layoutSubtreeIfNeeded()
    await Task.yield()
    window.layoutIfNeeded()
    defer { window.close() }

    return split.sidebar.isCollapsed
  }

  @Test(arguments: [true, false])
  func theSeedIsWhatTheAutosaveRestores(collapsed: Bool) async {
    #expect(await opened(shows: nil, seededCollapsed: collapsed) == collapsed)
  }

  @Test(arguments: [true, false])
  func theWindowsOwnSidebarFlagWinsOverTheSharedAutosave(shows: Bool) async {
    #expect(await opened(shows: shows, seededCollapsed: shows) == !shows)
  }
}
