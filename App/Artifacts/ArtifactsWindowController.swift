import AppKit
import TheseusCore

private extension NSToolbarItem.Identifier {
  static let artifactsReload = NSToolbarItem.Identifier("artifactsReload")
  static let artifactsOpenInBrowser = NSToolbarItem.Identifier("artifactsOpenInBrowser")
}

/// The local artifacts found in the projects in one window: the list on the left, the picked artifact's page on the right.
/// It answers the Viewer's selectors, so the Viewer menu's Reload, Back, Forward, Copy Address and Open in Browser work here too.
final class ArtifactsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSUserInterfaceValidations {
  static let shared = ArtifactsWindowController()
  private static let selectionKey = "ArtifactsSelection"
  private let sidebar = ArtifactsSidebar()
  private let page = ArtifactPage()
  private var lastFetch: Date?
  private var fetching: Task<Void, Never>?

  private init() {
    let split = NSSplitViewController()
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    let toolbar = NSToolbar(identifier: "Artifacts")

    sidebarItem.minimumThickness = 220
    sidebarItem.maximumThickness = 400
    split.splitViewItems = [sidebarItem, NSSplitViewItem(viewController: page)]
    split.splitView.autosaveName = "Artifacts"

    let window = NSWindow(contentViewController: split)

    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.title = String(localized: .artifactsTitle)
    window.setContentSize(NSSize(width: 1100, height: 760))
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("Artifacts")
    super.init(window: window)
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    window.toolbar = toolbar
    window.delegate = self

    sidebar.selectedId = UserDefaults.standard.string(forKey: Self.selectionKey)
    sidebar.onSelect = { [unowned self] artifact in
      UserDefaults.standard.set(artifact.folder.path, forKey: Self.selectionKey)
      show(artifact)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)

    if lastFetch == nil { fetch() }
  }

  /// Opens the window on the artifact in `folder`.
  func showArtifact(at folder: String) {
    UserDefaults.standard.set(folder, forKey: Self.selectionKey)
    sidebar.select(folder)
    showWindow(nil)

    if lastFetch != nil, let artifact = sidebar.selectedRow { show(artifact) }
  }

  /// A window brought back after a minute searches again, so it follows artifacts made elsewhere.
  func windowDidBecomeKey(_ notification: Notification) {
    if let lastFetch, Date.now.timeIntervalSince(lastFetch) > 60 { fetch() }
  }

  /// Serves the artifact if nothing serves it yet, then shows its page.
  private func show(_ artifact: LocalArtifact) {
    window?.subtitle = artifact.manifest.name

    guard let app = NSApp.delegate as? AppDelegate else { return }

    do {
      page.show(try app.localArtifacts.open(artifact.folder))
    } catch {
      page.show(failure: error, for: artifact)
    }
  }

  /// Searches the projects and the folders already served. The last list stays on screen while a search runs.
  private func fetch() {
    guard fetching == nil, let app = NSApp.delegate as? AppDelegate else { return }

    let roots = app.workspace.projects.filter { !$0.isScratch }.map(\.path) + app.localArtifacts.servers.map(\.artifact.folder)

    fetching = Task {
      let found = await Task.detached { findArtifacts(in: roots) }.value
      sidebar.show(found)
      app.search.found(found)

      if let artifact = sidebar.selectedRow { show(artifact) }

      lastFetch = .now
      fetching = nil
    }
  }

  // MARK: Commands

  /// The artifact a context menu was opened on, or the selected one for a menu bar or toolbar command.
  private func address(_ sender: Any?) -> URL? { ((sender as? NSMenuItem)?.representedObject as? LocalArtifact ?? sidebar.selectedRow)?.url }

  @objc func reloadViewerPage(_ sender: Any?) {
    if page.shown != nil { page.webView.reload() }

    fetch()
  }

  @objc func viewerBack(_ sender: Any?) { page.webView.goBack() }

  @objc func viewerForward(_ sender: Any?) { page.webView.goForward() }

  @objc func openItemInBrowser(_ sender: Any?) {
    if let url = address(sender) { NSWorkspace.shared.open(url) }
  }

  @objc func copyItemAddress(_ sender: Any?) {
    guard let url = address(sender) else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
  }

  func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    switch item.action {
    case #selector(viewerBack(_:)): page.shown != nil && page.webView.canGoBack
    case #selector(viewerForward(_:)): page.shown != nil && page.webView.canGoForward
    case #selector(openItemInBrowser(_:)), #selector(copyItemAddress(_:)): address(item) != nil
    default: true
    }
  }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .artifactsReload, .artifactsOpenInBrowser] }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) + [.space] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    let spec: [NSToolbarItem.Identifier: (LocalizedStringResource, String, Selector)] = [
      .artifactsReload: (.menuViewerReloadPage, "arrow.clockwise", #selector(reloadViewerPage(_:))),
      .artifactsOpenInBrowser: (.viewerItemOpenInBrowser, "safari", #selector(openItemInBrowser(_:)))
    ]

    guard let (title, symbol, action) = spec[identifier] else { return nil }

    let item = NSToolbarItem(itemIdentifier: identifier)

    item.label = String(localized: title)
    item.toolTip = item.label
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label)
    item.action = action
    item.isBordered = true
    return item
  }
}

extension AppDelegate {
  @objc func showArtifacts(_ sender: Any?) { ArtifactsWindowController.shared.showWindow(sender) }
}
