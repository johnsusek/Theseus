import TheseusCore

/// Makes the applet tabs of a Viewer, which its page cache keeps. A cooled tab lets go of its view; its applet stays loaded.
@MainActor
final class ViewerAppletPages: ViewerPageFactory {
  let kinds: [ViewerItem.Kind] = [.applet]
  private unowned let viewer: Viewer
  private let runtime: AppletRuntime

  init(viewer: Viewer, runtime: AppletRuntime) {
    self.viewer = viewer
    self.runtime = runtime
  }

  var loaded: [AppletPage] { viewer.pages.loaded.compactMap { $0 as? AppletPage } }

  func page(for itemId: String) -> AppletPage? { viewer.pages.mostRecent(for: itemId) as? AppletPage }
  func page(withId id: String) -> AppletPage? { viewer.pages.page(withId: id) as? AppletPage }

  /// Loads the item's applet for a tab with no page. An address whose applet Theseus cannot find leaves the tab empty.
  func open(_ item: ViewerItem) {
    guard let address = MountAddress(item.address) else { return }

    guard let folder = runtime.folder(for: address) else { return log.error("No applet has the id in \(address.url.absoluteString, privacy: .public)") }

    guard viewer.projectWindow.isProject, Library.Item.isAppletFolder(folder, in: viewer.projectWindow.project) else {
      viewer.projectWindow.presentError(ToolFailure(Library.Item.appletLocation))
      return
    }

    runtime.trust.approveClaudeWork(folder)

    // Web tabs count from 1 too, and a tool names a tab of either kind by its id. An empty mount is the applet's first tab.
    let page = AppletPage(id: "applet-\(viewer.pages.nextId(for: self))", itemId: item.id, loaded: runtime.load(folder), item: address.mount, url: address.url, runtime: runtime) { [weak viewer] in viewer?.projectWindow }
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
