import TheseusCore
import WebKit

/// Creates, loads, cools and closes the live WebKit pages behind a Viewer's tabs.
@MainActor
final class ViewerLivePages {
  private unowned let viewer: Viewer
  private let pages = ViewerPages<LivePage>()
  /// Tabs restored from disk get one chance to load before an unreachable server closes them.
  private var restoredTabs: Set<String> = []

  init(viewer: Viewer) { self.viewer = viewer }

  var loaded: [LivePage] { pages.loaded }

  func mostRecent(for id: String) -> LivePage? { pages.mostRecent(for: id) }
  func use(_ page: LivePage) { pages.use(page) }
  func drive(_ page: LivePage) { pages.drive(page) }
  func restoreTabs(_ ids: [String]) { restoredTabs = Set(ids) }

  func open(itemId: String?, isUsers: Bool, configuration: WKWebViewConfiguration? = nil) -> LivePage {
    pages.open({ id in
      let page = LivePage(id: id, viewer: viewer, itemId: itemId, configuration: configuration)
      page.isUsers = isUsers
      viewer.prepareToShowPage()
      return page
    }, attach: viewer.viewController.add)
  }

  /// Makes the chosen tab's page the most recent, loading it again if it has gone cold.
  func activate(_ item: ViewerItem) {
    if let page = pages.mostRecent(for: item.id) { return pages.use(page) }

    let page = open(itemId: item.id, isUsers: item.origin == .opened)

    if let url = URL(string: item.address) { page.load(url, readAccess: viewer.folder) }

    pages.use(page)
  }

  /// The page a tool names by its tab id, or the one showing.
  func page(_ id: String?) throws -> LivePage {
    guard let id else {
      guard let page = viewer.shownPage else { throw ToolFailure("No tab is in front; navigate or tabs_create opens one, and tabs_context lists the others.") }

      return page
    }
    guard let page = pages.page(withId: id) else { throw ToolFailure("No tab has id \(id); tabs_context lists them.") }

    return page
  }

  /// Reuses a site's live page, or loads its item, the blank page showing, or a new page.
  func page(showing url: URL, isUsers: Bool) -> LivePage {
    if let id = ViewerItems.pageId(url) {
      if let page = pages.mostRecent(for: id) { return page }

      if viewer.item(id) != nil { return open(itemId: id, isUsers: isUsers) }
    }

    return viewer.shownPage.flatMap { $0.isBlank ? $0 : nil } ?? open(itemId: nil, isUsers: isUsers)
  }

  func load(_ address: String, in page: LivePage) throws {
    guard let url = BrowserAddress.url(from: address, in: viewer.folder) else { throw ToolFailure("\(address) is not an address.") }

    load(url, in: page)
  }

  func load(_ url: URL, in page: LivePage) {
    let moved = page.isBlank && ViewerItems.pageId(url).map { move(page, to: $0, address: url.absoluteString) } == true

    page.load(url, readAccess: viewer.folder)

    if moved { viewer.refresh() }
  }

  private func move(_ page: LivePage, to id: String, address: String) -> Bool {
    guard id != page.itemId, !viewer.isPinned(page.itemId) else { return false }

    let previous = page.itemId
    page.itemId = id
    viewer.pageMoved(page, from: previous, address: address)
    return true
  }

  func pageMetadataChanged(_ page: LivePage) {
    guard pages.contains(page), viewer.remember(page) else { return }

    viewer.refreshPageMetadata(for: page.itemId)
  }

  func pageLoaded(_ page: LivePage, isFailure: Bool) {
    guard pages.contains(page) else { return }

    if restoredTabs.remove(page.itemId) != nil, isFailure, page.cannotConnect, viewer.tabs.contains(page.itemId), !viewer.isPinned(page.itemId) {
      return viewer.closeTab(page.itemId)
    }

    let moved = move(page, to: page.url.flatMap(ViewerItems.pageId) ?? page.blankItemId, address: page.url?.absoluteString ?? "")
    var metadataChanged = false

    if !isFailure {
      let remembered = viewer.remember(page)
      let kept = page.opensForUser && viewer.keep(page)
      metadataChanged = remembered || kept

      // Waits for the page's fonts and, when it can be seen, two frames, so the thumbnail shows the page painted. WebKit runs no
      // animation frames for a hidden tab or an occluded window, so those wait only for fonts; the snapshot draws them itself. A page
      // that never settles gives up after 2 s in its own timer, since WebKit can't cancel a script call.
      let webView = page.webView
      let isVisible = webView.window?.occlusionState.contains(.visible) == true && !webView.isHiddenOrHasHiddenAncestor
      let settled = "await Promise.race([Promise.all([document.fonts.ready, frames ? new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))) : null]), new Promise(done => setTimeout(done, 2000))])"

      Task { [weak self] in
        do {
          _ = try await webView.callAsyncJavaScript(settled, arguments: ["frames": isVisible], in: nil, contentWorld: LivePage.world)
        } catch {
          log.error("Could not wait for \(webView.url?.absoluteString ?? "a page", privacy: .public) to paint: \(error.localizedDescription, privacy: .public)")
        }

        guard let self, pages.contains(page), !page.webView.isLoading, let image = await page.snapshot() else { return }
        guard pages.contains(page), !viewer.isClosed else { return }

        viewer.thumbnails.setSnapshot(image, for: page.itemId)
      }
    }

    page.opensForUser = false

    if moved {
      viewer.refresh()
    } else if metadataChanged {
      viewer.refreshPageMetadata(for: page.itemId)
    }
  }

  func finishDriving() {
    if pages.finishDriving() { coolSpares() }
  }

  /// Cools all but the page showing and the few used last, or with `all`, every page no running turn drives.
  func coolSpares(all: Bool = false) {
    for page in pages.coolingCandidates(shown: all ? nil : viewer.shownPage, limit: all ? 0 : ViewerCooling.limit) { cool(page) }
  }

  private func cool(_ page: LivePage) {
    guard pages.remove(page) else { return }

    let isLast = pages.mostRecent(for: page.itemId) == nil
    let takesPicture = !page.isBlank && !page.showsFailure && viewer.keepsItem(page.itemId) && isLast

    if page.isBlank, isLast { viewer.discardBlankTab(page.itemId) }

    // The window can close during the snapshot, and the Viewer's conversation is unowned, so a closed Viewer is left alone.
    Task { [weak viewer] in
      let image = takesPicture ? await page.snapshot() : nil
      guard let viewer else { return }

      viewer.viewController.remove(page)
      guard !viewer.isClosed else { return }

      if let image { viewer.thumbnails.setSnapshot(image, for: page.itemId) }

      viewer.refresh()
    }
  }

  func close(_ page: LivePage) {
    guard pages.remove(page) else { return }

    viewer.viewController.remove(page)
  }

  func close(for id: String? = nil) {
    pages.removeAll(for: id, beforeRemoving: viewer.viewController.remove)
  }
}

extension LivePage: ViewerPage {}
