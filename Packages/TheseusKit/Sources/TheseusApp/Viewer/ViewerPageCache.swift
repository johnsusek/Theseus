import AppKit
import TheseusCore

/// Makes one kind's pages for a Viewer, which it opens in the Viewer's page cache.
@MainActor
protocol ViewerPageFactory: AnyObject {
  /// The kinds of item whose pages it makes.
  var kinds: [ViewerItem.Kind] { get }
  /// Opens a page for an item whose tab has none, or leaves the tab empty when the item cannot show.
  func open(_ item: ViewerItem)
  /// The item's tab came to the front, with its page loaded when it could be.
  func presented(_ item: ViewerItem)
  /// One of its pages went cold and left the Viewer.
  func cooled(_ page: any ViewerTabPage)
}

extension ViewerPageFactory {
  func presented(_ item: ViewerItem) {}
  func cooled(_ page: any ViewerTabPage) {}
}

/// The pages behind a Viewer's tabs that are loaded now, whatever their kind. Each kind's factory numbers its own pages and keeps a
/// few of them live, and a tab whose page has gone cold loads it again when it is selected.
@MainActor
final class ViewerPageCache {
  private unowned let viewer: Viewer
  private let pages = ViewerPages<any ViewerTabPage> { $0 }
  /// Which factory made each page, by the page's id.
  private var owners: [String: any ViewerPageFactory] = [:]
  /// The pages waiting for their picture before they go cold.
  private var cooling: Set<String> = []

  init(viewer: Viewer) { self.viewer = viewer }

  var loaded: [any ViewerTabPage] { pages.loaded }

  func page(withId id: String) -> (any ViewerTabPage)? { pages.page(withId: id) }
  func mostRecent(for itemId: String) -> (any ViewerTabPage)? { pages.mostRecent(for: itemId) }
  func contains(_ page: any ViewerTabPage) -> Bool { pages.contains(page) }
  func use(_ page: any ViewerTabPage) { pages.use(page) }
  func drive(_ page: any ViewerTabPage) { pages.drive(page) }

  /// The id for the next page `factory` makes, counted apart from other factories' pages.
  func nextId(for factory: any ViewerPageFactory) -> String { pages.nextId(in: ObjectIdentifier(factory)) }

  private var factories: [any ViewerPageFactory] { [viewer.livePages, viewer.extensionPages, viewer.modPages] }

  /// Shows a page `factory` made, and keeps it with the Viewer's other pages.
  func open(_ page: any ViewerTabPage, by factory: any ViewerPageFactory) {
    viewer.prepareToShowPage()
    owners[page.id] = factory
    pages.open(page) { viewer.viewController.add($0) }
  }

  /// Makes the item's page the most recent, asking its kind's factory for one when it has gone cold.
  func activate(_ item: ViewerItem) {
    guard let factory = factories.first(where: { $0.kinds.contains(item.kind) }) else { return }

    if let page = pages.mostRecent(for: item.id) { pages.use(page) } else { factory.open(item) }

    factory.presented(item)
  }

  /// A turn's end frees the pages its tools used.
  func finishDriving() {
    if pages.finishDriving() { coolSpares() }
  }

  /// Cools all but the page showing and the few each factory used last, or with `all`, every page no running turn drives.
  func coolSpares(all: Bool = false) {
    for factory in factories {
      let candidates = pages.coolingCandidates(shown: all ? nil : viewer.shown, limit: all ? 0 : ViewerCooling.limit) { owners[$0.id] === factory }

      for page in candidates where !cooling.contains(page.id) { cool(page, by: factory, all: all) }
    }
  }

  /// A page with a picture to take keeps showing until it has it, and then cools only if it is still one to cool and not the page a
  /// Viewer on screen shows, since a tab selected, driven or shown again meanwhile uses it.
  private func cool(_ page: any ViewerTabPage, by factory: any ViewerPageFactory, all: Bool) {
    let isLast = !pages.loaded.contains { $0 !== page && $0.itemId == page.itemId }
    guard page.hasPicture, isLast, viewer.keepsItem(page.itemId) else { return leave(page) }

    cooling.insert(page.id)
    Task { [weak self] in
      let image = await page.snapshot()
      guard let self else { return }

      cooling.remove(page.id)
      let onScreen = viewer.isOnScreen ? viewer.shown : nil
      guard pages.stillToCool(page, shown: all ? nil : viewer.shown, onScreen: onScreen, limit: all ? 0 : ViewerCooling.limit, among: { self.owners[$0.id] === factory }) else { return }

      if let image { viewer.thumbnails.setSnapshot(image, for: page.itemId) }

      leave(page)
    }
  }

  private func leave(_ page: any ViewerTabPage) {
    guard pages.remove(page) else { return }

    let factory = owners[page.id]
    release(page)
    factory?.cooled(page)
    viewer.refresh()
  }

  /// Closes a page, as a tool or the page itself asks.
  func close(_ page: any ViewerTabPage) {
    if pages.remove(page) { release(page) }
  }

  /// Closes the item's pages, or every page.
  func close(for itemId: String? = nil) { pages.removeAll(for: itemId, beforeRemoving: release) }

  /// Takes a page that leaves the cache out of the view, and lets go of what it holds.
  private func release(_ page: any ViewerTabPage) {
    owners[page.id] = nil
    page.stop()
    viewer.viewController.remove(page)
  }
}
