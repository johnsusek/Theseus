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

  /// File > Close: closes the selected unpinned tab, or moves off a pinned one to the nearest unpinned tab. With none open but the
  /// start page, or the Viewer hidden, it closes the window.
  @objc func closeTabOrWindow(_ sender: Any?) {
    let items = tabs.group.items
    let unpinned = items.filter { !$0.isPinned && $0.id != ViewerTabs.homeId }

    guard isOnScreen, !unpinned.isEmpty, let selection = tabs.selection, let index = items.firstIndex(where: { $0.id == selection }) else {
      NSApp.keyWindow?.performClose(sender)
      return
    }

    guard items[index].isPinned else { return closeTab(selection) }

    if let nearest = items[index...].first(where: { !$0.isPinned }) ?? items[..<index].last(where: { !$0.isPinned }) { present(nearest.id) }
  }

  @objc func showNextViewerTab(_ sender: Any?) { step(1) }

  @objc func showPreviousViewerTab(_ sender: Any?) { step(-1) }

  @objc func viewerBack(_ sender: Any?) { shownPage?.webView.goBack() }

  @objc func viewerForward(_ sender: Any?) { shownPage?.webView.goForward() }

  /// Reloads the page or file showing, or stops a page while it loads.
  @objc func reloadViewerPage(_ sender: Any?) {
    if isOnScreen, let selected, selected.kind == .file { return reload(selected.id) }

    guard let webView = shownPage?.webView else {
      if let selected, selected.kind == .page { present(selected.id) }

      return
    }

    if webView.isLoading { webView.stopLoading() } else { webView.reload() }
  }

  private var canToggleViewerFileEditing: Bool {
    isOnScreen && selected?.kind == .file && (viewController.canEditFile || viewController.isEditingFile)
  }

  private var fileEditingCommandTitle: LocalizedStringResource { viewController.isEditingFile ? .menuViewerPreviewFile : .menuViewerEditFile }

  @objc func toggleViewerFileEditing(_ sender: Any?) {
    guard canToggleViewerFileEditing else { return }
    guard !viewController.isEditingFile else { return viewController.previewFile() }

    do {
      try beginFileEditing()
    } catch {
      showError(error, as: String(localized: .viewerEditFileFailed), on: conversation.window)
    }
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

    if id == selectedId, canToggleViewerFileEditing { entries.insert((fileEditingCommandTitle, #selector(toggleViewerFileEditing(_:))), at: 0) }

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
      if selected?.kind == .file {
        menuItem.title = String(localized: .viewerReloadFile)
        return isOnScreen
      }

      menuItem.title = String(localized: shownPage?.webView.isLoading == true ? .menuViewerStopLoading : .menuViewerReloadPage)
      return selected?.kind == .page
    case #selector(toggleViewerFileEditing(_:)):
      menuItem.title = String(localized: fileEditingCommandTitle)
      return canToggleViewerFileEditing
    case #selector(saveViewerFile(_:)):
      return canSaveViewerFile
    case #selector(showItemInConversation(_:)):
      return target(menuItem)?.turn != nil
    default:
      return true
    }
  }
}
