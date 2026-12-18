import AppKit
import SwiftUI
@_spi(Host) import TheseusExtensionKit
import TheseusCore

/// An extension's Viewer tab running in Theseus: the window's instance of the newest build, and the view that shows the tab's
/// content. Claude's browser tools call it a tab, as they do a web page.
@MainActor
final class ExtensionPage: NSObject, ViewerPage {
  let id: String
  let itemId: String
  var lastUsed = 0
  let loaded: LoadedExtension
  /// The `ViewerTab` this page shows, by its id.
  let tab: String
  let view: ExtensionPageView
  /// The elements the tools read, by ref.
  let tree = ExtensionTree()
  private unowned let viewer: Viewer
  /// The build whose view shows.
  private(set) var shownGeneration = 0
  private var thumbnail: Task<Void, Never>?

  init(id: String, itemId: String, loaded: LoadedExtension, tab: String, viewer: Viewer) {
    self.id = id
    self.itemId = itemId
    self.loaded = loaded
    self.tab = tab
    self.viewer = viewer
    view = ExtensionPageView(identifier: "extension-page-\(id)")
    super.init()

    view.onOpen = { [weak self] file, line in self?.viewer.show(.file(file, line: line)) }
    view.menuItems = { [weak self] in self.map { $0.viewer.menuItems(for: $0.itemId) } ?? [] }
    loaded.observe(self) { [weak self] in self?.refresh() }
    refresh()
  }

  var address: ExtensionAddress { ExtensionAddress(id: loaded.id, tab: tab) }

  /// The window's instance of the build this page shows.
  var instance: ExtensionInstance? { viewer.conversation.app.extensionLoader.instance(of: loaded, in: viewer.conversation.host) }

  /// Stops following the extension, as when the tab closes or goes cold.
  func stop() {
    thumbnail?.cancel()
    loaded.stopObserving(self)
  }

  /// Shows what the newest build makes of this tab, or why it cannot. A matched tab keeps its hosting view and gets a new root view; a
  /// build that no longer declares the tab closes it.
  private func refresh() {
    let state: ExtensionEntry.State? = switch viewer.conversation.app.extensionLoader.approval(of: loaded.folder) {
    case .needsApproval: .needsApproval
    case .off: .off
    case .crashed: .crashed
    case .on: nil
    }

    // An extension that is not on shows no view, so none of its code runs in the tab.
    if let state {
      view.clear()
      shownGeneration = 0
      view.status = .stopped(title: state.title, detail: loaded.folder.path)
      return
    }

    switch loaded.build.result {
    case .failed(let diagnostics, let output):
      view.status = .errors(diagnostics.filter { $0.severity == .error }, output: output)
    case .unavailable(let reason):
      view.status = .stopped(title: String(localized: .extensionCannotBuild), detail: reason)
    case .built(_, let generation):
      if let failure = loaded.failure, failure.generation == generation { view.status = .stopped(title: String(localized: .extensionCannotRun), detail: failure.reason) }
    case nil:
      view.status = .building
    }

    guard let instance, instance.generation != shownGeneration else { return }

    guard let content = instance.main.viewerTabs.first(where: { $0.id == tab }) else {
      let itemId = itemId
      shownGeneration = instance.generation
      // The page is in the middle of announcing to its observers.
      Task { [weak viewer] in viewer?.closeTab(itemId) }
      return
    }

    shownGeneration = instance.generation
    view.show(AnyView(content.content().environment(\.theseus, instance.context)))

    if case .built = loaded.build.result, loaded.failure == nil { view.status = .running }

    // The picture for the start page waits for the view to settle after a build.
    thumbnail?.cancel()
    thumbnail = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(600))
      } catch {
        return
      }

      guard let self, let picture = view.picture else { return }

      viewer.thumbnails.setSnapshot(picture, for: itemId)
    }
  }
}
