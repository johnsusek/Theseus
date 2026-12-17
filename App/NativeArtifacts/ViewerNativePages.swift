import AppKit
import TheseusCore

/// Starts, cools and closes the native artifacts behind a Viewer's tabs. A running one holds a helper process, so only a few stay.
@MainActor
final class ViewerNativePages {
  private unowned let viewer: Viewer
  private let pages = ViewerPages<NativePage>()

  init(viewer: Viewer) { self.viewer = viewer }

  var loaded: [NativePage] { pages.loaded }

  func page(for itemId: String) -> NativePage? { pages.mostRecent(for: itemId) }
  func page(withId id: String) -> NativePage? { pages.page(withId: id) }
  func drive(_ page: NativePage) { pages.drive(page) }

  /// Makes the item's artifact the most recent, starting it when it is not running.
  func activate(_ item: ViewerItem, artifact: LocalArtifact) {
    if let page = pages.mostRecent(for: item.id) { return pages.use(page) }

    _ = pages.open({ id in
      viewer.prepareToShowPage()
      // Web tabs count from 1 too, and a tool names a tab of either kind by its id.
      return NativePage(id: "native-\(id)", itemId: item.id, artifact: artifact, viewer: viewer, builds: viewer.conversation.app.nativeBuilds)
    }, attach: viewer.viewController.add)
  }

  func finishDriving() {
    if pages.finishDriving() { coolSpares() }
  }

  /// Cools all but the artifact showing and the few used last, or with `all`, every one no running turn drives.
  func coolSpares(all: Bool = false) {
    for page in pages.coolingCandidates(shown: all ? nil : viewer.shownNative, limit: all ? 0 : ViewerCooling.limit) { cool(page) }
  }

  /// A cooled artifact leaves its last frame as its item's picture.
  private func cool(_ page: NativePage) {
    guard pages.remove(page) else { return }

    if let picture = page.picture, viewer.keepsItem(page.itemId) { viewer.thumbnails.setSnapshot(picture, for: page.itemId) }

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
