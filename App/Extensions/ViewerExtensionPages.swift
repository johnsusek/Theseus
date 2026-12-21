import AppKit
import TheseusCore

/// Makes the extension tabs of a Viewer, which its page cache keeps. A cooled tab lets go of its view; its extension stays loaded.
@MainActor
final class ViewerExtensionPages: ViewerPageFactory {
  let kinds: [ViewerItem.Kind] = [.native]
  private unowned let viewer: Viewer
  private let loader: ArtifactRuntime

  init(viewer: Viewer, loader: ArtifactRuntime) {
    self.viewer = viewer
    self.loader = loader
  }

  var loaded: [ExtensionPage] { viewer.pages.loaded.compactMap { $0 as? ExtensionPage } }

  func page(for itemId: String) -> ExtensionPage? { viewer.pages.mostRecent(for: itemId) as? ExtensionPage }
  func page(withId id: String) -> ExtensionPage? { viewer.pages.page(withId: id) as? ExtensionPage }

  /// Loads the item's artifact for a tab with no page. An address whose artifact Theseus cannot find leaves the tab empty.
  func open(_ item: ViewerItem) {
    guard let address = MountAddress(item.address) else { return }

    guard let folder = loader.folder(for: address) else { return log.error("No artifact has the id in \(address.url.absoluteString, privacy: .public)") }

    let conversation = viewer.conversation
    // Web tabs count from 1 too, and a tool names a tab of either kind by its id. An empty mount is the artifact's first tab.
    let page = ExtensionPage(id: "extension-\(viewer.pages.nextId(for: self))", itemId: item.id, loaded: loader.load(folder), item: address.mount, url: address.url, loader: loader) { [weak conversation] in conversation?.host }
    let itemId = item.id

    page.label = { [weak viewer] in viewer?.item(itemId)?.label }
    page.onGone = { [weak viewer] in viewer?.closeTab(itemId) }
    page.view.onCancel = { [weak viewer] in viewer?.closeTab(itemId) }
    page.view.onOpen = { [weak viewer] file, line in viewer?.show(.file(file, place: line.map(FilePlace.line))) }
    page.view.menuItems = { [weak viewer, weak page] in page.flatMap { viewer?.menuItems(for: $0) } ?? [] }
    page.start()
    viewer.pages.open(page, by: self)
  }
}
