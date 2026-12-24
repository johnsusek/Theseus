import AppKit
import TheseusCore
import TheseusUI

/// The Viewer's menu commands, its toolbar buttons and the context menus of an item and of a page. They reach the Viewer of the window
/// in front through the conversation on screen.
extension Viewer: NSMenuItemValidation {
  @objc func toggleViewer(_ sender: Any?) {
    guard !isVisible else { return hide() }

    show()

    let pins = pinIds

    // A Viewer with only the start page open shows the first pinned tab in its place.
    if tabs.isHomeSelected, tabs.ids == [ViewerTabs.homeId], let pinned = pins.first {
      tabs.discard(ViewerTabs.homeId, pinned: pins)
      return present(pinned)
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

  @objc func reopenClosedViewerTab(_ sender: Any?) {
    guard let id = tabs.popClosed() else { return NSSound.beep() }
    guard item(id) != nil else { return }

    tabs.open(id, pinned: pinIds)
    present(id)
  }

  /// Opens the start page with the keyboard in the address field, where an address typed loads in its place.
  @objc func newViewerTab(_ sender: Any?) {
    tabs.openHome()
    show()
    refresh()
    viewController.focusAddress()
  }

  /// File > Close: closes the selected unpinned tab, the start page included, or moves off a pinned one to the nearest unpinned tab.
  /// The last tab, with none pinned, closes and hides the Viewer. With only pinned tabs left, or the Viewer hidden or in another window
  /// than the key one, it closes the key window.
  @objc func closeTabOrWindow(_ sender: Any?) {
    let pins = pinIds
    let items = tabIds

    guard isVisible, viewController.view.window === NSApp.keyWindow, items.contains(where: { !pins.contains($0) }), let selection = tabs.selection, let index = items.firstIndex(of: selection) else {
      NSApp.keyWindow?.performClose(sender)
      return
    }

    if items.count == 1 {
      guard selection != ViewerTabs.homeId, let pending = change({ $0.apply(.close(selection), pinned: $1) }) else { return hide() }

      Task { if await pending.value { hide() } }
      return
    }

    guard pins.contains(selection) else { return closeTab(selection) }

    if let nearest = items[index...].first(where: { !pins.contains($0) }) ?? items[..<index].last(where: { !pins.contains($0) }) { present(nearest) }
  }

  @objc func showNextViewerTab(_ sender: Any?) { step(1) }

  @objc func showPreviousViewerTab(_ sender: Any?) { step(-1) }

  /// The first tab with unsaved edits after the selection, wrapping. The selected tab counts only while the Viewer is hidden.
  var nextUnsavedTab: String? {
    guard drafts.hasUnsaved else { return nil }

    let items = tabIds
    let start = items.firstIndex { $0 == tabs.selection }.map { $0 + 1 } ?? 0

    return (items[start...] + items[..<start]).first { id in
      drafts.unsaved(at: item(id)?.fileURL) != nil && (id != tabs.selection || !isVisible)
    }
  }

  @objc func showNextUnsavedViewerTab(_ sender: Any?) {
    guard let id = nextUnsavedTab else { return }

    show()
    present(id)
  }

  /// The page showing can go back, or its tab took the start page's place.
  var canGoBack: Bool { isVisible && (shown?.canGoBack == true || selectedId.map(tabs.fromHome.contains) == true) }

  /// The page showing can go forward, or the start page can open again the tab Back left.
  var canGoForward: Bool { isVisible && (shown?.canGoForward == true || (tabs.isHomeSelected && tabs.homeForward != nil)) }

  /// Follows a two-finger swipe to and from the start page, with what shows sliding over it. A page's own history leaves the swipe
  /// to its web view.
  func trackSwipe(_ event: NSEvent) -> Bool {
    let pageGoesBack = shown?.canGoBack == true
    let back = selectedId.map(tabs.fromHome.contains) == true && !pageGoesBack
    let forward = canGoForward
    guard back || forward, !pageGoesBack else { return false }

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

  @objc func toggleMarkdownSource(_ sender: Any?) {
    guard isVisible, selected?.kind == .file else { return }

    viewController.toggleMarkdownSource()
  }

  @objc func toggleLineWrap(_ sender: Any?) {
    guard isVisible, viewController.fileView.showsSourceText else { return }

    projectWindow.wrapsLines.toggle()
  }

  @objc func viewerBack(_ sender: Any?) {
    guard canGoBack else { return }

    if let page = shown, page.canGoBack { return page.goBack() }

    guard let selectedId, tabs.fromHome.contains(selectedId) else { return }

    if record.isPinned(selectedId) {
      tabs.openHome()
      return refresh()
    }

    change { $0.backToHome(from: selectedId, pinned: $1) }
  }

  @objc func viewerForward(_ sender: Any?) {
    guard canGoForward else { return }

    if let page = shown, page.canGoForward { return page.goForward() }

    if tabs.isHomeSelected, let id = tabs.homeForward { present(id) }
  }

  /// Reloads the page or file showing, or stops a page while it loads.
  @objc func reloadViewerPage(_ sender: Any?) {
    guard isVisible, let selected, supportsReload(selected) else { return }

    if let page = shown, page.isLoading { return page.stopLoading() }

    reload(selected.id)
  }

  @objc func saveViewerFile(_ sender: Any?) {
    guard isVisible, let draft = drafts.unsaved(at: selected?.fileURL) else { return }

    do {
      try drafts.save(draft)
    } catch {
      showError(error, as: String(localized: .viewerSaveFileFailed), on: window)
    }
  }

  // MARK: Context menus

  /// A page's context menu: the page's own items, then its item's menu.
  func menuItems(for page: any ViewerTabPage) -> [NSMenuItem] {
    let own = page.menuItems

    return own.isEmpty ? menuItems(for: page.itemId) : own + [.separator()] + menuItems(for: page.itemId)
  }

  /// An item's context menu, the same on its tab, on its icon on the start page and on the item showing. A file's starts with the
  /// file browser's menu.
  func menuItems(for id: String) -> [NSMenuItem] {
    guard let item = item(id) else { return [] }

    var entries: [(LocalizedStringResource, Selector)] = [(.viewerItemShowInConversation, #selector(showItemInConversation(_:)))]

    if item.kind != .file { entries.insert(contentsOf: [(.viewerItemCopyAddress, #selector(copyItemAddress(_:))), (.viewerItemOpenInBrowser, #selector(openItemInBrowser(_:)))], at: 0) }

    let own = entries.map { title, action in
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = self
      entry.representedObject = id
      return entry
    }

    let commands = own + (appletFolder(item).map { artifactCommands.menuItems(folder: $0, tabId: id) } ?? [])
    return item.kind == .file ? fileActions.menuItems(for: [URL(filePath: item.address)]) + [.separator()] + commands : commands
  }

  /// The item a context menu was opened on, or the selection for a menu bar command.
  private func itemId(_ sender: Any?) -> String? { (sender as? NSMenuItem)?.representedObject as? String ?? selectedId }

  private func target(_ sender: Any?) -> ViewerItem? { itemId(sender).flatMap { item($0) } }

  @objc func copyItemAddress(_ sender: Any?) {
    if let item = target(sender) { copyToPasteboard(item.address) }
  }

  @objc func openItemInBrowser(_ sender: Any?) {
    if let url = target(sender).flatMap({ URL(string: $0.address) }) { NSWorkspace.shared.open(url) }
  }

  /// Shows the turn that first showed the item, in the conversation it was in.
  @objc func showItemInConversation(_ sender: Any?) {
    guard let item = target(sender), let id = item.session, let turn = item.turn, let session = services.workspace.session(id) else { return }

    services.windows.showConversation(session, in: projectWindow)
    services.windows.conversation(for: session)?.showFound(turn: turn, query: nil)
  }

  /// A bookmark's menu on the start page: a file's or server's own menu, then Remove Bookmark.
  func bookmarkMenuItems(_ link: ItemLink) -> [NSMenuItem] {
    switch link.kind {
    case .file: return fileActions.menuItems(for: [URL(filePath: link.key)])
    case .server:
      let items = projectWindow.servers.items(for: .server(link.key))
      let links = linkMenuItems([link], target: projectWindow.sessionCommands)
      return items.isEmpty ? links : items + [.separator()] + links
    default: return linkMenuItems([link], target: projectWindow.sessionCommands)
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleViewer(_:)):
      menuItem.title = String(localized: isVisible ? .menuViewHideViewer : .menuViewShowViewer)
      return true
    case #selector(closeViewerTab(_:)):
      return isVisible && !(tabs.isHomeSelected && tabIds.count == 1)
    case #selector(reopenClosedViewerTab(_:)):
      return !tabs.closed.isEmpty
    case #selector(showNextViewerTab(_:)), #selector(showPreviousViewerTab(_:)):
      return isVisible && tabIds.count > 1
    case #selector(showNextUnsavedViewerTab(_:)):
      return nextUnsavedTab != nil
    case #selector(toggleMarkdownSource(_:)):
      menuItem.state = viewController.showsMarkdownSource ? .on : .off
      return isVisible && selected?.kind == .file && viewController.canShowMarkdownSource
    case #selector(toggleLineWrap(_:)):
      menuItem.state = projectWindow.wrapsLines ? .on : .off
      return isVisible && selected?.kind == .file && viewController.fileView.showsSourceText
    case #selector(viewerBack(_:)):
      return canGoBack
    case #selector(viewerForward(_:)):
      return canGoForward
    case #selector(reloadViewerPage(_:)):
      if selected?.kind == .file {
        menuItem.title = String(localized: .viewerReloadFile)
        return isVisible
      }

      menuItem.title = String(localized: shown?.isLoading == true ? .menuViewerStopLoading : .menuViewerReloadPage)
      return isVisible && selected.map(supportsReload) == true
    case #selector(saveViewerFile(_:)):
      return isVisible && drafts.unsaved(at: selected?.fileURL) != nil
    case #selector(copyItemAddress(_:)):
      return target(menuItem).map { $0.kind != .file } == true && (isVisible || menuItem.representedObject != nil)
    case #selector(openItemInBrowser(_:)):
      return target(menuItem)?.kind.canOpenInBrowser == true && (isVisible || menuItem.representedObject != nil)
    case #selector(showItemInConversation(_:)):
      return target(menuItem).map { $0.session != nil && $0.turn != nil } == true
    default:
      return true
    }
  }
}
