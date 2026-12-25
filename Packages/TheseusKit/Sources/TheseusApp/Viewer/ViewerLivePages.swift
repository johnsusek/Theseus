import ConversationKit
import TheseusCore
import WebKit

/// Creates and loads the live WebKit pages behind a Viewer's tabs, which its page cache keeps.
@MainActor
final class ViewerLivePages: ViewerPageFactory {
  let kinds: [ViewerItem.Kind] = [.web, .webArtifact]
  private unowned let viewer: Viewer
  private let services: AppServices
  /// Tabs restored from disk get one chance to load before an unreachable server closes them.
  private var restoredTabs: Set<String> = []

  init(viewer: Viewer, services: AppServices) {
    self.viewer = viewer
    self.services = services
  }

  var loaded: [LivePage] { viewer.pages.loaded.compactMap { $0 as? LivePage } }

  func mostRecent(for id: String) -> LivePage? { viewer.pages.mostRecent(for: id) as? LivePage }
  func restoreTabs(_ ids: [String]) { restoredTabs = Set(ids) }

  /// `configuration` is the one WebKit hands over for a window the page opens; nil makes the Viewer's own.
  func open(itemId: String?, isUsers: Bool, configuration: WKWebViewConfiguration? = nil) -> LivePage {
    let configuration = configuration ?? LivePage.configuration(artifacts: services.artifactScheme)
    let page = LivePage(id: viewer.pages.nextId(for: self), viewer: viewer, itemId: itemId, configuration: configuration)

    page.isUsers = isUsers
    viewer.pages.open(page, by: self)
    return page
  }

  /// Loads a cold tab's page again.
  func open(_ item: ViewerItem) {
    let page = open(itemId: item.id, isUsers: item.origin == .opened)

    if let url = URL(string: item.address) { page.load(url, readAccess: viewer.folder) }
  }

  /// A blank page that leaves its tab with no page takes the tab with it.
  func cooled(_ page: any ViewerTabPage) {
    guard let page = page as? LivePage, page.isBlank, viewer.pages.mostRecent(for: page.itemId) == nil else { return }

    if !viewer.record.isPinned(page.itemId) { viewer.tabs.discard(page.itemId, pinned: viewer.pinIds) }
  }

  /// Loads `url` for the user where its site already shows, in the blank page showing or in a new page, and selects it, or without
  /// `selecting` opens it behind the tab selected. The page it lands on is kept.
  func show(_ url: URL, reloads: Bool, selecting: Bool = true) {
    let page = page(showing: url, isUsers: true, selecting: selecting)

    if reloads || page.url != url {
      page.opensForUser = true
      load(url, in: page)
    } else {
      keep(page)
    }

    viewer.bring(page, selecting: selecting)
  }

  @discardableResult
  private func keep(_ page: LivePage) -> Bool {
    guard let url = page.url, let id = ViewerItems.pageId(url), id == page.itemId || viewer.record.isPinned(page.itemId) else { return false }

    return viewer.keep(ViewerEntry(id: page.itemId, address: url.absoluteString, title: page.title))
  }

  /// Keeps where a page is under its item, for when the page has gone cold, and with what the user opened.
  private func remember(_ page: LivePage) -> Bool {
    guard !page.showsFailure, let url = page.url, let id = ViewerItems.pageId(url), id == page.itemId || viewer.record.isPinned(page.itemId) else { return false }

    return viewer.record.history.remember(ViewerEntry(id: page.itemId, address: url.absoluteString, title: page.title))
  }

  /// The page a tool of `conversation` names by its tab id, or with no id the one its tools act on, as ``Viewer/frontPage(for:)`` finds it.
  func page(_ id: String?, for conversation: ConversationController) throws -> LivePage {
    guard let id else {
      guard let page = viewer.frontPage(for: conversation) else { throw ToolFailure("No tab is in front; navigate or tabs_create opens one, and tabs_context lists the others.") }

      return page
    }
    guard let page = viewer.pages.page(withId: id) as? LivePage else { throw ToolFailure("No tab has id \(id); tabs_context lists them.") }

    return page
  }

  /// Reuses a site's live page, or loads its item, the blank page showing unless the page is to open behind it, or a new page.
  func page(showing url: URL, isUsers: Bool, selecting: Bool = true) -> LivePage {
    if let id = ViewerItems.pageId(url) {
      if let page = mostRecent(for: id) { return page }

      if viewer.item(id) != nil { return open(itemId: id, isUsers: isUsers) }
    }

    return viewer.shownPage.flatMap { $0.isBlank && selecting ? $0 : nil } ?? open(itemId: nil, isUsers: isUsers)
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

  /// Moves a page's tab after it navigates to another site's item.
  private func move(_ page: LivePage, to id: String, address: String) -> Bool {
    guard id != page.itemId, !viewer.record.isPinned(page.itemId) else { return false }

    let previous = page.itemId
    page.itemId = id

    if viewer.item(id) == nil { viewer.record.history.setPlace(ViewerEntry(id: id, address: address, title: page.title)) }

    viewer.tabs.rename(previous, to: id, pinned: viewer.pinIds)

    return true
  }

  func pageMetadataChanged(_ page: LivePage) {
    guard viewer.pages.contains(page), remember(page) else { return }

    viewer.refreshPageMetadata(for: page.itemId)
  }

  func pageLoaded(_ page: LivePage, isFailure: Bool) {
    guard viewer.pages.contains(page) else { return }

    if restoredTabs.remove(page.itemId) != nil, isFailure, page.cannotConnect, viewer.hasTab(page.itemId), !viewer.record.isPinned(page.itemId) {
      return viewer.closeTab(page.itemId)
    }

    let moved = move(page, to: page.url.flatMap(ViewerItems.pageId) ?? page.blankItemId, address: page.url?.absoluteString ?? "")
    var metadataChanged = false

    if !isFailure {
      let remembered = remember(page)
      let kept = page.opensForUser && keep(page)
      metadataChanged = remembered || kept

      // Waits for the page's fonts and, when it can be seen, two frames, so the thumbnail shows the page painted. WebKit runs no
      // animation frames for a hidden tab or an occluded window, so those wait only for fonts; the snapshot draws them itself. A page
      // that never settles gives up after 2 s in its own timer, since WebKit can't cancel a script call.
      let webView = page.webView
      let isVisible = webView.window?.occlusionState.contains(.visible) == true && !webView.isHiddenOrHasHiddenAncestor
      let settled = "await Promise.race([Promise.all([document.fonts.ready, frames ? new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))) : null]), new Promise(done => setTimeout(done, 2000))])"

      Task { [weak viewer] in
        do {
          _ = try await webView.callAsyncJavaScript(settled, arguments: ["frames": isVisible], in: nil, contentWorld: LivePage.world)
        } catch {
          log.error("Could not wait for \(webView.url?.absoluteString ?? "a page", privacy: .public) to paint: \(error.localizedDescription, privacy: .public)")
        }

        guard let viewer, viewer.pages.contains(page), !page.webView.isLoading, let image = await page.snapshot() else { return }
        guard viewer.pages.contains(page), !viewer.isClosed else { return }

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
}
