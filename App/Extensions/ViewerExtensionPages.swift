import AppKit
import TheseusCore

/// Opens, cools and closes the extension tabs of a Viewer. A cooled tab lets go of its view; its extension stays loaded.
@MainActor
final class ViewerExtensionPages {
  private unowned let viewer: Viewer
  private let pages = ViewerPages<ExtensionPage>()

  init(viewer: Viewer) { self.viewer = viewer }

  var loaded: [ExtensionPage] { pages.loaded }

  func page(for itemId: String) -> ExtensionPage? { pages.mostRecent(for: itemId) }
  func page(withId id: String) -> ExtensionPage? { pages.page(withId: id) }
  func drive(_ page: ExtensionPage) { pages.drive(page) }

  /// Makes the item's tab the most recent, loading its extension when the tab has no page. An address whose folder is gone stays cold.
  func activate(_ item: ViewerItem, address: ExtensionAddress) {
    if let page = pages.mostRecent(for: item.id) { return pages.use(page) }

    let app = viewer.conversation.app
    guard let folder = ExtensionLoader.folder(id: address.id, project: viewer.conversation.project) else { return }

    let loaded = app.extensionLoader.load(folder)

    _ = pages.open({ id in
      viewer.prepareToShowPage()
      // Web tabs count from 1 too, and a tool names a tab of either kind by its id.
      return ExtensionPage(id: "extension-\(id)", itemId: item.id, loaded: loaded, tab: address.tab, viewer: viewer)
    }, attach: viewer.viewController.add)
  }

  func finishDriving() {
    if pages.finishDriving() { coolSpares() }
  }

  /// Cools all but the tab showing and the few used last, or with `all`, every one no running turn drives.
  func coolSpares(all: Bool = false) {
    for page in pages.coolingCandidates(shown: all ? nil : viewer.shownExtension, limit: all ? 0 : ViewerCooling.limit) { cool(page) }
  }

  /// A cooled tab leaves its last picture as its item's.
  private func cool(_ page: ExtensionPage) {
    guard pages.remove(page) else { return }

    if let picture = page.view.picture, viewer.keepsItem(page.itemId) { viewer.thumbnails.setSnapshot(picture, for: page.itemId) }

    page.stop()
    viewer.viewController.remove(page)
    viewer.refresh()
  }

  func close(for id: String? = nil) {
    pages.removeAll(for: id) { page in
      page.stop()
      viewer.viewController.remove(page)
    }
  }
}
