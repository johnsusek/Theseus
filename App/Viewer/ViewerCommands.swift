import AppKit

/// The Viewer's menu commands, its toolbar buttons and the context menus of an item and of a page. They reach the Viewer of the conversation on screen
/// through its window.
extension Viewer: NSMenuItemValidation {
  @objc func toggleViewer(_ sender: Any?) {
    guard !isOnScreen else { return hide() }

    show()

    let unpinned = tabs.group.items.filter { !$0.isPinned }.map(\.id)

    // A Viewer with only the start page open shows the first pinned tab in its place.
    if tabs.isHomeSelected, unpinned == [ViewerTabs.homeId], let pinned = tabs.group.items.first(where: \.isPinned) {
      tabs.discard(ViewerTabs.homeId)
      return present(pinned.id)
    }

    if tabs.isHomeSelected { viewController.focusAddress() }
  }

  @objc func openViewerLocation(_ sender: Any?) {
    show()
    viewController.focusAddress()
  }

  @objc func closeViewerTab(_ sender: Any?) {
    if let selection = tabs.selection { closeTab(selection) }
  }

  /// File > Close: closes the selected unpinned tab, or moves off a pinned one to the nearest unpinned tab. On a pinned tab with
  /// nowhere to move, it does nothing while the Viewer has focus. The start page beside pinned tabs closes to the nearest of them. With
  /// no other tabs open, or the Viewer hidden, it closes the window.
  @objc func closeTabOrWindow(_ sender: Any?) {
    let items = tabs.group.items
    let unpinned = items.filter { !$0.isPinned && $0.id != ViewerTabs.homeId }
    let responder = NSApp.keyWindow?.firstResponder as? NSView
    let hasFocus = responder?.isDescendant(of: viewController.view) == true
    let selected = tabs.selection.flatMap { selection in items.firstIndex { $0.id == selection } }

    if isOnScreen, hasFocus, let selected, items[selected].isPinned, unpinned.isEmpty { return }

    // The start page beside pinned tabs gives way to the nearest of them instead of closing the window.
    if isOnScreen, tabs.isHomeSelected, unpinned.isEmpty, let index = selected,
      let pinned = items[index...].first(where: \.isPinned) ?? items[..<index].last(where: \.isPinned) {
      tabs.discard(ViewerTabs.homeId)
      return present(pinned.id)
    }

    guard isOnScreen, !unpinned.isEmpty, let index = selected else {
      NSApp.keyWindow?.performClose(sender)
      return
    }

    guard items[index].isPinned else { return closeTab(items[index].id) }

    if let nearest = items[index...].first(where: { !$0.isPinned }) ?? items[..<index].last(where: { !$0.isPinned }) { present(nearest.id) }
  }

  @objc func showNextViewerTab(_ sender: Any?) { step(1) }

  @objc func showPreviousViewerTab(_ sender: Any?) { step(-1) }

  /// The page showing can go back, or its tab took the start page's place.
  var canGoBack: Bool { shownPage?.webView.canGoBack == true || selectedId.map(tabs.fromHome.contains) == true }

  /// The page showing can go forward, or the start page can open again the tab Back left.
  var canGoForward: Bool { shownPage?.webView.canGoForward == true || (tabs.isHomeSelected && tabs.homeForward != nil) }

  /// Follows a two-finger swipe to and from the start page, with what shows sliding over it. A page's own history leaves the swipe
  /// to its web view.
  func trackSwipe(_ event: NSEvent) -> Bool {
    let webView = shownPage?.webView
    let back = selectedId.map(tabs.fromHome.contains) == true && webView?.canGoBack != true
    let forward = canGoForward
    guard back || forward, webView?.canGoBack != true else { return false }

    viewController.beginSwipe(toHome: back)
    event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: forward ? -1 : 0, max: back ? 1 : 0) { [weak self] amount, _, isComplete, _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        self.viewController.swipe(amount)
        guard isComplete else { return }

        self.viewController.endSwipe()

        if amount >= 1 { self.viewerBack(nil) } else if amount <= -1 { self.viewerForward(nil) }
      }
    }

    return true
  }

  @objc func viewerBack(_ sender: Any?) {
    if let webView = shownPage?.webView, webView.canGoBack {
      webView.goBack()
      return
    }

    guard let selectedId, tabs.fromHome.contains(selectedId) else { return }

    change { $0.backToHome(from: selectedId) }
  }

  @objc func viewerForward(_ sender: Any?) {
    if let webView = shownPage?.webView, webView.canGoForward {
      webView.goForward()
      return
    }

    if tabs.isHomeSelected, let id = tabs.homeForward { present(id) }
  }

  /// Reloads the page or file showing, or stops a page while it loads.
  @objc func reloadViewerPage(_ sender: Any?) {
    if isOnScreen, let selected, selected.kind == .file { return reload(selected.id) }

    guard let webView = shownPage?.webView else {
      if let selected, selected.kind == .page { present(selected.id) }

      return
    }

    if webView.isLoading { webView.stopLoading() } else { webView.reload() }
  }

  private var canSaveViewerFile: Bool {
    isOnScreen && selectedId.flatMap(dirtyFileDraftURL(for:)) != nil
  }

  @objc func saveViewerFile(_ sender: Any?) {
    guard isOnScreen, let selectedId, let draft = dirtyFileDraftURL(for: selectedId) else { return }

    do {
      try viewController.saveFileDraft(at: draft)
    } catch {
      showError(error, as: String(localized: .viewerSaveFileFailed), on: conversation.window)
    }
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

  // MARK: Servers

  /// Opens a running server's page, or starts the server, which opens its page once it answers.
  func openServer(_ name: String) {
    let servers = conversation.host.servers

    if let server = servers.server(named: name), server.isRunning { return servers.openPage(server) }

    Task { await servers.start(name) }
  }

  /// A server's menu on the start page: Open Page, Stop and Restart while it runs, Start while it does not, and Show Log once it has run.
  func serverMenuItems(_ name: String) -> [NSMenuItem] {
    let servers = conversation.host.servers
    let server = servers.server(named: name)
    var entries: [(LocalizedStringResource, Selector, AnyObject)] = [(.serverStart, #selector(WindowServers.startServer(_:)), servers)]

    if server?.isRunning == true {
      entries = [(.serverOpenPageCommand, #selector(WindowServers.openServerPage(_:)), servers), (.serverStop, #selector(WindowServers.stopServer(_:)), servers), (.serverRestart, #selector(WindowServers.restartServer(_:)), servers)]
    }

    if server != nil { entries.append((.serverShowLog, #selector(showLogOfServer(_:)), self)) }

    return entries.map { title, action, target in
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = target
      entry.representedObject = name
      return entry
    }
  }

  @objc func showLogOfServer(_ sender: NSMenuItem) {
    if let name = sender.representedObject as? String { conversation.host.servers.panel?.showLog(name) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleViewer(_:)):
      menuItem.title = String(localized: isOnScreen ? .menuViewHideViewer : .menuViewShowViewer)
      return true
    case #selector(closeViewerTab(_:)):
      return isOnScreen && !(tabs.isHomeSelected && tabs.group.items.count == 1)
    case #selector(reopenClosedViewerTab(_:)):
      return !tabs.closed.isEmpty
    case #selector(showNextViewerTab(_:)), #selector(showPreviousViewerTab(_:)):
      return isOnScreen && tabs.group.items.count > 1
    case #selector(viewerBack(_:)):
      return canGoBack
    case #selector(viewerForward(_:)):
      return canGoForward
    case #selector(reloadViewerPage(_:)):
      if selected?.kind == .file {
        menuItem.title = String(localized: .viewerReloadFile)
        return isOnScreen
      }

      menuItem.title = String(localized: shownPage?.webView.isLoading == true ? .menuViewerStopLoading : .menuViewerReloadPage)
      return selected?.kind == .page
    case #selector(saveViewerFile(_:)):
      return canSaveViewerFile
    case #selector(copyItemAddress(_:)), #selector(openItemInBrowser(_:)):
      return target(menuItem)?.kind == .page && (isOnScreen || menuItem.representedObject != nil)
    case #selector(showItemInConversation(_:)):
      return target(menuItem)?.turn != nil
    default:
      return true
    }
  }
}
