import AppKit
import TheseusCore
import TheseusUI

/// The Viewer's menu commands, its toolbar buttons and the context menus of an item and of a page. They reach the Viewer of the conversation on screen
/// through its window.
extension Viewer: NSMenuItemValidation {
  @objc func toggleViewer(_ sender: Any?) {
    guard !isVisible else { return hide() }

    reveal()

    let unpinned = tabs.group.items.filter { !$0.isPinned }.map(\.id)

    // A Viewer with only the start page open shows the first pinned tab in its place.
    if tabs.isHomeSelected, unpinned == [ViewerTabs.homeId], let pinned = tabs.group.items.first(where: \.isPinned) {
      tabs.discard(ViewerTabs.homeId)
      return present(pinned.id)
    }

    if tabs.isHomeSelected { viewController.focusAddress() }
  }

  @objc func openViewerLocation(_ sender: Any?) {
    reveal()
    viewController.focusAddress()
  }

  @objc func closeViewerTab(_ sender: Any?) {
    if let selection = tabs.selection { closeTab(selection) }
  }

  /// File > Close: closes the selected unpinned tab, the start page included, or moves off a pinned one to the nearest unpinned tab.
  /// The last tab, with none pinned, closes and hides the Viewer. With only pinned tabs left, or the Viewer hidden, it closes the window.
  @objc func closeTabOrWindow(_ sender: Any?) {
    let items = tabs.group.items

    guard isVisible, items.contains(where: { !$0.isPinned }), let selection = tabs.selection,
      let index = items.firstIndex(where: { $0.id == selection }) else {
      NSApp.keyWindow?.performClose(sender)
      return
    }

    if items.count == 1 {
      guard selection != ViewerTabs.homeId, let pending = change({ $0.apply(.close(selection)) }) else { return hide() }

      Task { if await pending.value { hide() } }
      return
    }

    guard items[index].isPinned else { return closeTab(selection) }

    if let nearest = items[index...].first(where: { !$0.isPinned }) ?? items[..<index].last(where: { !$0.isPinned }) { present(nearest.id) }
  }

  @objc func showNextViewerTab(_ sender: Any?) { step(1) }

  @objc func showPreviousViewerTab(_ sender: Any?) { step(-1) }

  /// The first tab with unsaved edits after the selection, wrapping. The selected tab counts only while the Viewer is hidden.
  var nextUnsavedTab: String? {
    let items = tabs.group.items
    let start = items.firstIndex { $0.id == tabs.selection }.map { $0 + 1 } ?? 0

    return (items[start...] + items[..<start]).first { $0.isEdited && ($0.id != tabs.selection || !isVisible) }?.id
  }

  @objc func showNextUnsavedViewerTab(_ sender: Any?) {
    guard let id = nextUnsavedTab else { return }

    reveal()
    present(id)
  }

  /// The page showing can go back, or its tab took the start page's place.
  var canGoBack: Bool { isVisible && (shownPage?.webView.canGoBack == true || selectedId.map(tabs.fromHome.contains) == true) }

  /// The page showing can go forward, or the start page can open again the tab Back left.
  var canGoForward: Bool { isVisible && (shownPage?.webView.canGoForward == true || (tabs.isHomeSelected && tabs.homeForward != nil)) }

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

  @objc func toggleMarkdownSource(_ sender: Any?) {
    guard isVisible, selected?.kind == .file else { return }

    viewController.fileView.toggleSource()
    viewController.refreshToolbar()
  }

  @objc func viewerBack(_ sender: Any?) {
    guard canGoBack else { return }

    if let webView = shownPage?.webView, webView.canGoBack {
      webView.goBack()
      return
    }

    guard let selectedId, tabs.fromHome.contains(selectedId) else { return }

    if isPinned(selectedId) {
      tabs.openHome()
      return refresh()
    }

    change { $0.backToHome(from: selectedId) }
  }

  @objc func viewerForward(_ sender: Any?) {
    guard canGoForward else { return }

    if let webView = shownPage?.webView, webView.canGoForward {
      webView.goForward()
      return
    }

    if tabs.isHomeSelected, let id = tabs.homeForward { present(id) }
  }

  /// Reloads the page or file showing, or stops a page while it loads.
  @objc func reloadViewerPage(_ sender: Any?) {
    guard isVisible, let selected, supportsReload(selected) else { return }

    if let webView = shownPage?.webView, webView.isLoading { return webView.stopLoading() }

    reload(selected.id)
  }

  private var canSaveViewerFile: Bool {
    isVisible && viewController.fileView.dirtyDraftURL(at: selected?.fileURL) != nil
  }

  @objc func saveViewerFile(_ sender: Any?) {
    guard isVisible, let draft = viewController.fileView.dirtyDraftURL(at: selected?.fileURL) else { return }

    do {
      try viewController.fileView.saveDraft(at: draft)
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

    let commands = own + (appFolder(item).map { artifactMenuItems(folder: $0, tabId: id) } ?? [])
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

  @objc func showItemInConversation(_ sender: Any?) {
    if let turn = target(sender)?.turn { conversation.showTurn(turn) }
  }

  /// The folder of the native artifact a tab shows.
  func appFolder(_ item: ViewerItem) -> URL? { MountAddress(item.address).flatMap(conversation.host.app.extensionLoader.folder(for:)) }

  private func commandAppFolder(_ sender: Any?) -> URL? {
    let represented = (sender as? NSMenuItem)?.representedObject

    if let folder = represented as? URL { return folder }
    if let id = represented as? String { return item(id).flatMap(appFolder) }

    let host = conversation.host

    if let sidebar = host.split.container {
      switch sidebar.visibleKind {
      case .artifacts:
        if let folder = sidebar.artifacts.selectedFolder { return folder }
      case .extensionList(let address):
        return host.app.extensionLoader.folder(for: address)
      default: break
      }
    }

    return isVisible ? selected.flatMap(appFolder) : nil
  }

  func artifactMenuItems(folder: URL, tabId: String? = nil) -> [NSMenuItem] {
    let actions: [(LocalizedStringResource, Selector)] = [
      (.appKeepMenu, #selector(keepAsApp(_:))),
      (.artifactMenuUndoSend, #selector(undoSend(_:))),
      (.artifactVouchAllow, #selector(vouchForApp(_:))),
      (.artifactMenuShowSource, #selector(showAppSource(_:))),
      (.artifactMenuRemove, #selector(removeApp(_:)))
    ]

    return actions.compactMap { title, action in
      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = (tabId as Any?) ?? folder
      return validateMenuItem(item) ? item : nil
    }
  }

  /// Puts back the data the agent's last `send_to_app` replaced.
  @objc func undoSend(_ sender: Any?) {
    guard let folder = commandAppFolder(sender) else { return }

    Task {
      do {
        try await conversation.host.app.extensionLoader.undoSend(folder)
      } catch {
        showError(error, as: String(localized: .appSendUndoFailed), on: conversation.window)
      }
    }
  }

  /// Vouches again for an artifact whose sources changed outside Claude, so Claude can read and control it.
  @objc func vouchForApp(_ sender: Any?) {
    guard let folder = commandAppFolder(sender) else { return }

    conversation.host.app.extensionLoader.vouch(for: folder, window: conversation.window)
  }

  private func linkedApp(_ folder: URL) -> AppSource? {
    do {
      return try AppSource.read(appFolder: folder)
    } catch {
      log.error("Source of \(folder.path, privacy: .public) unreadable: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Opens the app's folder on GitHub at the commit it came from.
  @objc func showAppSource(_ sender: Any?) {
    guard let source = commandAppFolder(sender).flatMap(linkedApp), let link = URL(string: source.address).flatMap(AppLink.init) else { return }

    let tree = link.path.isEmpty ? "" : "/" + link.path
    conversation.showInViewer(.page("https://github.com/\(link.owner)/\(link.repo)/tree/\(source.commit)\(tree)"))
  }

  @objc func removeApp(_ sender: Any?) {
    guard let folder = commandAppFolder(sender), linkedApp(folder) != nil else { return }

    do {
      let app = conversation.host.app
      try app.extensionLoader.removeLinkedApp(folder)

      let artifact = LocalArtifact.id(for: folder)
      let conversations = app.conversations
      let windows = Set(app.windows + conversations.map(\.host))

      for conversation in conversations { conversation.viewer.closeArtifact(artifact) }
      for window in windows { window.split.container?.removeArtifact(artifact) }
    } catch {
      showError(error, as: String(localized: .appLinkFailed), on: conversation.window)
    }
  }

  // MARK: Servers

  /// Opens a running server's page, or starts the server, which opens its page once it answers.
  func openServer(_ name: String) {
    let servers = conversation.host.servers

    if let server = servers.run(.server(name)), server.isRunning { return servers.openPage(server) }

    Task { await servers.start(.server(name)) }
  }

  /// A pin's menu on the start page: a file's or server's own menu, then Unpin and Add Bookmark.
  func pinMenuItems(_ link: ItemLink) -> [NSMenuItem] {
    switch link.kind {
    case .file: return fileActions.menuItems(for: [URL(filePath: link.key)])
    case .server: return serverMenuItems(link.key) + [.separator()] + linkMenuItems([link], target: conversation.host)
    default: return linkMenuItems([link], target: conversation.host)
    }
  }

  /// A server's menu on the start page: Open Page, Stop and Restart while it runs, Start while it does not, and Show Log once it has run.
  func serverMenuItems(_ name: String) -> [NSMenuItem] {
    let servers = conversation.host.servers
    let server = servers.run(.server(name))
    var entries: [(LocalizedStringResource, Selector, AnyObject)] = [(.serverStart, #selector(WindowServers.startServer(_:)), servers)]

    if server?.isRunning == true {
      entries = [(.serverOpenPageCommand, #selector(WindowServers.openServerPage(_:)), servers), (.serverStop, #selector(WindowServers.stopServer(_:)), servers), (.serverRestart, #selector(WindowServers.restartServer(_:)), servers)]
    }

    if server != nil { entries.append((.serverShowLog, #selector(showLogOfServer(_:)), self)) }

    return entries.map { title, action, target in
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = target
      entry.representedObject = PreviewServers.JobID.server(name)
      return entry
    }
  }

  @objc func showLogOfServer(_ sender: NSMenuItem) {
    if let job = sender.representedObject as? PreviewServers.JobID { conversation.host.servers.panel?.showLog(job) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleViewer(_:)):
      menuItem.title = String(localized: isVisible ? .menuViewHideViewer : .menuViewShowViewer)
      return true
    case #selector(closeViewerTab(_:)):
      return isVisible && !(tabs.isHomeSelected && tabs.group.items.count == 1)
    case #selector(reopenClosedViewerTab(_:)):
      return !tabs.closed.isEmpty
    case #selector(showNextViewerTab(_:)), #selector(showPreviousViewerTab(_:)):
      return isVisible && tabs.group.items.count > 1
    case #selector(showNextUnsavedViewerTab(_:)):
      return nextUnsavedTab != nil
    case #selector(toggleMarkdownSource(_:)):
      let file = viewController.fileView
      menuItem.state = file.showsSource ? .on : .off
      return isVisible && selected?.kind == .file && file.canShowSource
    case #selector(viewerBack(_:)):
      return canGoBack
    case #selector(viewerForward(_:)):
      return canGoForward
    case #selector(reloadViewerPage(_:)):
      if selected?.kind == .file {
        menuItem.title = String(localized: .viewerReloadFile)
        return isVisible
      }

      menuItem.title = String(localized: shownPage?.webView.isLoading == true ? .menuViewerStopLoading : .menuViewerReloadPage)
      return isVisible && selected.map(supportsReload) == true
    case #selector(saveViewerFile(_:)):
      return canSaveViewerFile
    case #selector(copyItemAddress(_:)):
      return target(menuItem)?.kind == .page && (isVisible || menuItem.representedObject != nil)
    case #selector(openItemInBrowser(_:)):
      // An artifact's, extension's or mod pane's address only resolves inside the app.
      return target(menuItem).map { $0.kind == .page && ![LocalArtifact.scheme, MountAddress.scheme, ModAddress.scheme].contains(URL(string: $0.address)?.scheme) } == true && (isVisible || menuItem.representedObject != nil)
    case #selector(showItemInConversation(_:)):
      return target(menuItem)?.turn != nil
    case #selector(keepAsApp(_:)):
      return keepFolder(menuItem).map(canKeepAsApp) == true
    case #selector(undoSend(_:)):
      return commandAppFolder(menuItem).map(conversation.host.app.extensionLoader.canUndoSend) == true
    case #selector(vouchForApp(_:)):
      let loader = conversation.host.app.extensionLoader
      return commandAppFolder(menuItem).map { loader.approval(of: $0) == .on && loader.vouchIsStale($0) } == true
    case #selector(showAppSource(_:)), #selector(removeApp(_:)):
      return commandAppFolder(menuItem).flatMap(linkedApp) != nil
    default:
      return true
    }
  }
}
