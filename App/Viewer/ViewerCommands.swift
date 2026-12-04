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
    openPage(isUsers: true)
    openViewerLocation(sender)
  }

  @objc func removeFromViewer(_ sender: Any?) {
    if let id = itemId(sender) { remove(id) }
  }

  private var selectedFileTab: String? {
    guard let selected, selected.kind == .file else { return nil }

    return fileTabs.items.first { $0.id == selected.address }?.id
  }

  @objc func keepFileTabOpen(_ sender: Any?) {
    if let id = selectedFileTab { handleFileTab(.promote(id)) }
  }

  @objc func toggleFileTabPin(_ sender: Any?) {
    if let id = selectedFileTab { handleFileTab(.togglePin(id)) }
  }

  @objc func closeOtherFileTabs(_ sender: Any?) {
    if let id = selectedFileTab { handleFileTab(.closeOthers(id)) }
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

  /// An item's context menu, the same on its icon and on the item showing. A file's starts with the file browser's menu.
  /// Remove is for any item the conversation did not show.
  func menuItems(for id: String) -> [NSMenuItem] {
    guard let item = items.first(where: { $0.id == id }) else { return [] }

    var entries: [(LocalizedStringResource, Selector)] = [(.viewerItemShowInConversation, #selector(showItemInConversation(_:)))]

    if item.kind == .page { entries.insert(contentsOf: [(.viewerItemCopyAddress, #selector(copyItemAddress(_:))), (.viewerItemOpenInBrowser, #selector(openItemInBrowser(_:)))], at: 0) }

    if !item.isPinned { entries.append((.viewerItemRemove, #selector(removeFromViewer(_:)))) }

    let own = entries.map { title, action in
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = self
      entry.representedObject = id
      return entry
    }

    return item.kind == .file ? fileActions.menuItems(for: [URL(filePath: item.address)]) + [.separator()] + own : own
  }

  /// The item a context menu was opened on, or the selection for a menu bar command.
  private func itemId(_ sender: Any?) -> String? { (sender as? NSMenuItem)?.representedObject as? String ?? selectedId }

  private func item(_ sender: Any?) -> ViewerItem? { itemId(sender).flatMap { id in items.first { $0.id == id } } }

  @objc func copyItemAddress(_ sender: Any?) {
    guard let item = item(sender) else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(item.address, forType: .string)
  }

  @objc func openItemInBrowser(_ sender: Any?) {
    if let url = item(sender).flatMap({ URL(string: $0.address) }) { NSWorkspace.shared.open(url) }
  }

  @objc func showItemInConversation(_ sender: Any?) {
    if let turn = item(sender)?.turn { conversation.showTurn(turn) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(keepFileTabOpen(_:)):
      return selectedFileTab == fileTabs.preview?.id && selectedFileTab != nil
    case #selector(toggleFileTabPin(_:)):
      let isPinned = fileTabs.items.first { $0.id == selectedFileTab }?.kind == .pinned
      menuItem.title = String(localized: isPinned ? .menuTabUnpin : .menuTabPin)
      return selectedFileTab != nil
    case #selector(closeOtherFileTabs(_:)):
      return selectedFileTab != nil && fileTabs.items.contains { $0.id != selectedFileTab && $0.kind != .pinned }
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
      return item(menuItem).map { !$0.isPinned } ?? false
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
