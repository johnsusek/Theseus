import AppKit

private extension NSToolbarItem.Identifier {
  static let artifactsReload = NSToolbarItem.Identifier("artifactsReload")
  static let artifactsOpenInBrowser = NSToolbarItem.Identifier("artifactsOpenInBrowser")
  static let artifactsShare = NSToolbarItem.Identifier("artifactsShare")
}

/// The account's hosted artifacts in one window: the list on the left, the picked artifact's claude.ai page on the right.
/// It answers the Viewer's selectors, so the Viewer menu's Reload, Back, Forward, Copy Address and Open in Browser work here too.
final class ArtifactsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate, NSUserInterfaceValidations {
  static let shared = ArtifactsWindowController()
  private static let selectionKey = "ArtifactsSelection"
  private let sidebar = ArtifactsSidebar()
  private let page = ArtifactPage()
  private var lastFetch: Date?
  private var fetching: Task<Void, Never>?
  private var share: NSSharingServicePickerToolbarItem?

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
    sidebar.onSelect = { [unowned self] row in
      UserDefaults.standard.set(row.id, forKey: Self.selectionKey)
      show(row)
    }
    sidebar.onRetry = { [unowned self] in fetch() }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)

    if lastFetch == nil { fetch() }
  }

  /// A window brought back after a minute fetches the list again, so it follows changes made elsewhere.
  func windowDidBecomeKey(_ notification: Notification) {
    if let lastFetch, Date.now.timeIntervalSince(lastFetch) > 60 { fetch() }
  }

  private func show(_ row: ArtifactRow) {
    page.show(row)
    window?.subtitle = row.title
    share?.isEnabled = true
  }

  /// The last list stays on screen while a fetch runs.
  private func fetch() {
    guard fetching == nil else { return }

    fetching = Task {
      do throws(ArtifactsFailure) {
        sidebar.show(try await ArtifactsClient.fetch())

        if let row = sidebar.selectedRow { show(row) }
      } catch {
        log.error("Artifact list fetch failed: \(error.headline, privacy: .public): \(error.detail, privacy: .public)")
        sidebar.show(error)
      }

      lastFetch = .now
      fetching = nil
    }
  }

  // MARK: Commands

  /// The artifact a context menu was opened on, or the selected one for a menu bar or toolbar command.
  private func address(_ sender: Any?) -> URL? { (sender as? NSMenuItem)?.representedObject as? URL ?? sidebar.selectedRow?.openURL }

  @objc func reloadViewerPage(_ sender: Any?) {
    if page.shownId != nil { page.webView.reload() }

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
    case #selector(viewerBack(_:)): page.shownId != nil && page.webView.canGoBack
    case #selector(viewerForward(_:)): page.shownId != nil && page.webView.canGoForward
    case #selector(openItemInBrowser(_:)), #selector(copyItemAddress(_:)): address(item) != nil
    default: true
    }
  }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .artifactsReload, .artifactsOpenInBrowser, .artifactsShare] }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) + [.space] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    if identifier == .artifactsShare {
      let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)

      item.label = String(localized: .artifactsShare)
      item.toolTip = item.label
      item.delegate = self
      item.isEnabled = sidebar.selectedRow != nil
      share = item
      return item
    }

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

  func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] { sidebar.selectedRow.map { [$0.openURL] } ?? [] }
}

extension AppDelegate {
  @objc func showArtifacts(_ sender: Any?) { ArtifactsWindowController.shared.showWindow(sender) }
}
