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

  /// Makes the item's tab the most recent, loading its artifact when the tab has no page. An address whose artifact Theseus cannot
  /// find leaves the tab empty.
  func activate(_ item: ViewerItem, address: MountAddress) {
    if let page = pages.mostRecent(for: item.id) { return pages.use(page) }

    let loader = viewer.conversation.app.extensionLoader
    guard let folder = loader.folder(for: address) else { return log.error("No artifact has the id in \(address.url.absoluteString, privacy: .public)") }

    _ = pages.open({ id in
      viewer.prepareToShowPage()
      let conversation = viewer.conversation
      // Web tabs count from 1 too, and a tool names a tab of either kind by its id. An empty mount is the artifact's first tab.
      let page = ExtensionPage(id: "extension-\(id)", itemId: item.id, loaded: loader.load(folder), item: address.mount, url: address.url, loader: loader) { [weak conversation] in conversation?.host }
      let itemId = item.id

      page.label = { [weak viewer] in viewer?.item(itemId)?.label }
      page.onGone = { [weak viewer] in viewer?.closeTab(itemId) }
      page.view.onCancel = { [weak viewer] in viewer?.closeTab(itemId) }
      page.view.onOpen = { [weak viewer] file, line in viewer?.show(.file(file, place: line.map(FilePlace.line))) }
      page.view.menuItems = { [weak viewer, weak page] in page.flatMap { viewer?.menuItems(for: $0) } ?? [] }
      page.start()
      return page
    }, attach: { viewer.viewController.add($0) })
  }

  func finishDriving() {
    if pages.finishDriving() { coolSpares() }
  }

  /// Cools all but the tab showing and the few used last, or with `all`, every one no running turn drives.
  func coolSpares(all: Bool = false) {
    for page in pages.coolingCandidates(shown: all ? nil : viewer.shownExtension, limit: all ? 0 : ViewerCooling.limit) { cool(page) }
  }

  private func cool(_ page: ExtensionPage) {
    guard pages.remove(page) else { return }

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
