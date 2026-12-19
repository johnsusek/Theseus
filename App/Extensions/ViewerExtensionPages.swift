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

  /// Makes the item's tab the most recent, loading its extension when the tab has no page.
  func activate(_ item: ViewerItem, address: ExtensionAddress) {
    if let page = pages.mostRecent(for: item.id) { return pages.use(page) }

    let folder = ExtensionLoader.folder(for: address, in: viewer.conversation.project)

    open(item, loaded: viewer.conversation.app.extensionLoader.load(folder), tab: address.tab, url: address.url)
  }

  /// Makes a native artifact's tab the most recent, loading the artifact when the tab has no page.
  func activate(_ item: ViewerItem, artifact: LocalArtifact) {
    if let page = pages.mostRecent(for: item.id) { return pages.use(page) }

    open(item, loaded: viewer.conversation.app.extensionLoader.loadArtifact(artifact.folder), tab: ExtensionSources.artifactTab, url: artifact.url)
  }

  private func open(_ item: ViewerItem, loaded: LoadedExtension, tab: String, url: URL) {
    _ = pages.open({ id in
      viewer.prepareToShowPage()
      let conversation = viewer.conversation
      // Web tabs count from 1 too, and a tool names a tab of either kind by its id.
      let page = ExtensionPage(id: "extension-\(id)", itemId: item.id, loaded: loaded, item: tab, url: url, loader: conversation.app.extensionLoader) { [weak conversation] in conversation?.host }
      let itemId = item.id

      page.label = { [weak viewer] in viewer?.item(itemId)?.label }
      page.onGone = { [weak viewer] in viewer?.closeTab(itemId) }
      page.view.onOpen = { [weak viewer] file, line in viewer?.show(.file(file, line: line)) }
      page.view.menuItems = { [weak viewer] in viewer?.menuItems(for: itemId) ?? [] }
      page.start()
      return page
    }, attach: viewer.viewController.add)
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
