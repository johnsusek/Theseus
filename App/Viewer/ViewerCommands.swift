import AppKit

/// The Viewer's menu commands, its toolbar buttons and the context menus of an item and of a page. They reach the Viewer of the conversation on screen
/// through its window, or through the Viewer's own window.
extension Viewer: NSMenuItemValidation {
  @objc func toggleViewer(_ sender: Any?) {
    guard !isOnScreen else { return hide() }

    show()

    if items.isEmpty { viewController.focusAddress() }
  }

  @objc func toggleViewerDetached(_ sender: Any?) {
    UserDefaults.standard.set(!isDetached, forKey: Self.detachedKey)
    wantsShown = true
    NotificationCenter.default.post(name: Self.settingsChanged, object: nil)

    if isDetached { windowController.window?.makeKeyAndOrderFront(nil) }
  }

  @objc func toggleViewerThumbnails(_ sender: Any?) {
    ViewerStrip.isOff.toggle()
    NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
  }

  @objc func openViewerLocation(_ sender: Any?) {
    show()
    viewController.focusAddress()
  }

  /// A blank page, kept once an address typed into it has loaded.
  @objc func newViewerPage(_ sender: Any?) {
    openPage()
    openViewerLocation(sender)
  }

  @objc func removeFromViewer(_ sender: Any?) {
    if let id = itemId(sender) { remove(id) }
  }

  @objc func showNextViewerItem(_ sender: Any?) { step(1) }

  @objc func showPreviousViewerItem(_ sender: Any?) { step(-1) }

  /// Moves the selection, around the ends, and shows the item.
  private func step(_ offset: Int) {
    guard !items.isEmpty else { return }

    let place = items.firstIndex { $0.id == selectedId }

    present(items[place.map { ($0 + offset + items.count) % items.count } ?? (offset > 0 ? 0 : items.count - 1)].id)
  }

  @objc func viewerBack(_ sender: Any?) { shownPage?.webView.goBack() }

  @objc func viewerForward(_ sender: Any?) { shownPage?.webView.goForward() }

  /// Reloads the page showing, stops it while it loads, or loads a cold page again.
  @objc func reloadViewerPage(_ sender: Any?) {
    guard let webView = shownPage?.webView else {
      if let selected, selected.kind == .page { present(selected.id) }

      return
    }

    if webView.isLoading { webView.stopLoading() } else { webView.reload() }
  }

  // MARK: Context menus

  /// A live page's context menu: its address, which cannot be picked, the page's navigation, then its item's menu.
  func menuItems(for page: LivePage) -> [NSMenuItem] {
    var entries: [NSMenuItem] = []

    if !page.isBlank, let address = page.url?.absoluteString {
      let shown = NSMenuItem(title: address, action: nil, keyEquivalent: "")

      shown.isEnabled = false
      entries += [shown, .separator()]
    }

    for (title, action) in [(LocalizedStringResource.menuViewerBack, #selector(viewerBack(_:))), (.menuViewerForward, #selector(viewerForward(_:))), (.menuViewerReloadPage, #selector(reloadViewerPage(_:)))] {
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = self
      entries.append(entry)
    }

    return entries + [.separator()] + menuItems(for: page.itemId)
  }

  /// An item's context menu, the same on its icon and on the item showing. Remove is only for a page the user opened.
  func menuItems(for id: String) -> [NSMenuItem] {
    guard let item = items.first(where: { $0.id == id }) else { return [] }

    let isFile = item.kind == .file
    var entries: [(LocalizedStringResource, Selector)] = [
      (isFile ? .viewerItemCopyPath : .viewerItemCopyAddress, #selector(copyItemAddress(_:))),
      (isFile ? .viewerItemRevealInFinder : .viewerItemOpenInBrowser, #selector(openItemOutside(_:))),
      (.viewerItemShowInConversation, #selector(showItemInConversation(_:)))
    ]

    if item.source == .user { entries.append((.viewerItemRemove, #selector(removeFromViewer(_:)))) }

    return entries.map { title, action in
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = self
      entry.representedObject = id
      return entry
    }
  }

  /// The item a context menu was opened on, or the selection for a menu bar command.
  private func itemId(_ sender: Any?) -> String? { (sender as? NSMenuItem)?.representedObject as? String ?? selectedId }

  private func item(_ sender: Any?) -> ViewerItem? { itemId(sender).flatMap { id in items.first { $0.id == id } } }

  @objc func copyItemAddress(_ sender: Any?) {
    guard let item = item(sender) else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(item.address, forType: .string)
  }

  /// A page opens in the user's own browser; a file is selected in Finder.
  @objc func openItemOutside(_ sender: Any?) {
    guard let item = item(sender) else { return }

    if item.kind == .file { return NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: item.address)]) }

    if let url = URL(string: item.address) { NSWorkspace.shared.open(url) }
  }

  @objc func showItemInConversation(_ sender: Any?) {
    if let turn = item(sender)?.turn { conversation.showTurn(turn) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleViewer(_:)):
      menuItem.title = String(localized: isOnScreen ? .menuViewHideViewer : .menuViewShowViewer)
      return true
    case #selector(toggleViewerDetached(_:)):
      menuItem.title = String(localized: isDetached ? .menuViewAttachViewer : .menuViewDetachViewer)
      return true
    case #selector(toggleViewerThumbnails(_:)):
      menuItem.title = String(localized: ViewerStrip.isOff ? .menuViewerShowThumbnails : .menuViewerHideThumbnails)
      return true
    case #selector(removeFromViewer(_:)):
      return item(menuItem)?.source == .user
    case #selector(showNextViewerItem(_:)), #selector(showPreviousViewerItem(_:)):
      return isOnScreen && items.count > 1
    case #selector(viewerBack(_:)):
      return shownPage?.webView.canGoBack == true
    case #selector(viewerForward(_:)):
      return shownPage?.webView.canGoForward == true
    case #selector(reloadViewerPage(_:)):
      menuItem.title = String(localized: shownPage?.webView.isLoading == true ? .menuViewerStopLoading : .menuViewerReloadPage)
      return selected?.kind == .page
    case #selector(showItemInConversation(_:)):
      return item(menuItem)?.turn != nil
    default:
      return true
    }
  }
}
