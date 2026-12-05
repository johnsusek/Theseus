import AppKit

/// The Viewer's menu commands, its toolbar buttons and the context menus of an item and of a page. They reach the Viewer of the conversation on screen
/// through its window, or through the Viewer's own window.
extension Viewer: NSMenuItemValidation {
  @objc func toggleViewer(_ sender: Any?) {
    guard !isOnScreen else { return hide() }

    show()

    if tabs.isHomeSelected { viewController.focusAddress() }
  }

  @objc func toggleViewerDetached(_ sender: Any?) {
    UserDefaults.standard.set(!isDetached, forKey: Self.detachedKey)
    wantsShown = true
    NotificationCenter.default.post(name: Self.settingsChanged, object: nil)

    if isDetached { windowController.window?.makeKeyAndOrderFront(nil) }
  }

  @objc func openViewerLocation(_ sender: Any?) {
    show()
    viewController.focusAddress()
  }

  @objc func newViewerTab(_ sender: Any?) { newTab() }

  @objc func closeViewerTab(_ sender: Any?) {
    if let selection = tabs.selection { closeTab(selection) }
  }

  @objc func reopenClosedViewerTab(_ sender: Any?) { reopenClosedTab() }

  @objc func showNextViewerTab(_ sender: Any?) { step(1) }

  @objc func showPreviousViewerTab(_ sender: Any?) { step(-1) }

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

  /// An item's context menu, the same on its tab, on its icon on the start page and on the item showing. A file's starts with the
  /// file browser's menu.
  func menuItems(for id: String) -> [NSMenuItem] {
    guard let item = item(id) else { return [] }

    var entries: [(LocalizedStringResource, Selector)] = [(.viewerItemShowInConversation, #selector(showItemInConversation(_:)))]

    if item.kind == .page { entries.insert(contentsOf: [(.viewerItemCopyAddress, #selector(copyItemAddress(_:))), (.viewerItemOpenInBrowser, #selector(openItemInBrowser(_:)))], at: 0) }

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

  private func target(_ sender: Any?) -> ViewerItem? { itemId(sender).flatMap { item($0) } }

  @objc func copyItemAddress(_ sender: Any?) {
    guard let item = target(sender) else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(item.address, forType: .string)
  }

  @objc func openItemInBrowser(_ sender: Any?) {
    if let url = target(sender).flatMap({ URL(string: $0.address) }) { NSWorkspace.shared.open(url) }
  }

  @objc func showItemInConversation(_ sender: Any?) {
    if let turn = target(sender)?.turn { conversation.showTurn(turn) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleViewer(_:)):
      menuItem.title = String(localized: isOnScreen ? .menuViewHideViewer : .menuViewShowViewer)
      return true
    case #selector(toggleViewerDetached(_:)):
      menuItem.title = String(localized: isDetached ? .menuViewAttachViewer : .menuViewDetachViewer)
      return true
    case #selector(closeViewerTab(_:)):
      return isOnScreen && !(tabs.isHomeSelected && tabs.group.items.count == 1)
    case #selector(reopenClosedViewerTab(_:)):
      return !tabs.closed.isEmpty
    case #selector(showNextViewerTab(_:)), #selector(showPreviousViewerTab(_:)):
      return isOnScreen && tabs.group.items.count > 1
    case #selector(viewerBack(_:)):
      return shownPage?.webView.canGoBack == true
    case #selector(viewerForward(_:)):
      return shownPage?.webView.canGoForward == true
    case #selector(reloadViewerPage(_:)):
      menuItem.title = String(localized: shownPage?.webView.isLoading == true ? .menuViewerStopLoading : .menuViewerReloadPage)
      return selected?.kind == .page
    case #selector(showItemInConversation(_:)):
      return target(menuItem)?.turn != nil
    default:
      return true
    }
  }
}
