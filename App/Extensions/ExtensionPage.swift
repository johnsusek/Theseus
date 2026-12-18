import AppKit
import ExtensionKit
import TheseusCore

/// An extension's Viewer tab, or a native artifact's: a scene of the runner showing the tab's view from the newest build loaded there.
/// The view's code runs in the runner, so a new build replaces it there with no step here. Claude's browser tools call it a tab, as
/// they do a web page.
@MainActor
final class ExtensionPage: NSObject, ViewerPage, EXHostViewControllerDelegate {
  let id: String
  let itemId: String
  var lastUsed = 0
  let loaded: LoadedExtension
  /// The `ViewerTab` this page shows, by its id.
  let tab: String
  /// The tab's address: `extension://` for an extension, `artifact://` for a native artifact.
  let url: URL
  let view: ExtensionPageView
  private let host = EXHostViewController()
  private unowned let viewer: Viewer
  /// The scene the host shows or is starting, nil when it shows none.
  private(set) var scene: RunnerScene?
  var loader: ExtensionLoader { viewer.conversation.app.extensionLoader }
  /// The tab's title as the Viewer shows it; a native artifact's comes from its manifest, not its build.
  var title: String { viewer.item(itemId).map(\.label).flatMap { $0.isEmpty ? nil : $0 } ?? loaded.contents?.name ?? loaded.id }

  init(id: String, itemId: String, loaded: LoadedExtension, tab: String, url: URL, viewer: Viewer) {
    self.id = id
    self.itemId = itemId
    self.loaded = loaded
    self.tab = tab
    self.url = url
    self.viewer = viewer
    view = ExtensionPageView(identifier: "extension-page-\(id)", remote: host.view)
    super.init()

    host.delegate = self
    host.placeholderView = NSView()
    view.onOpen = { [weak self] file, line in self?.viewer.show(.file(file, line: line)) }
    view.onRestart = { [weak self] in
      guard let self else { return }

      if loaded.build.kind == .artifact { loader.restartArtifact(loaded.folder) }
      if loader.runnerStopped { loader.retryRunner() }
    }
    view.menuItems = { [weak self] in self.map { $0.viewer.menuItems(for: $0.itemId) } ?? [] }
    loaded.observe(self) { [weak self] in self?.refresh() }
    refresh()
  }

  /// Stops following the extension and lets go of the scene, as when the tab closes or goes cold.
  func stop() {
    loaded.stopObserving(self)
    show(nil)
  }

  /// Shows what the newest build makes of this tab, or why it cannot. A build that no longer declares the tab closes it.
  private func refresh() {
    let loader = viewer.conversation.app.extensionLoader
    let state: ExtensionEntry.State? = switch loader.approval(of: loaded.folder) {
    case .needsApproval: .needsApproval
    case .off: .off
    case .crashed: .crashed
    case .on: nil
    }

    // An extension that is not on shows no scene, so none of its code runs for the tab. A native artifact is only ever off for a crash.
    if let state {
      show(nil)
      view.status = loaded.build.kind == .artifact ? .crashed(detail: loaded.folder.path) : .stopped(title: state.title, detail: loader.registryNotice ?? loaded.folder.path)
      return
    }

    if loader.runnerStopped {
      show(nil)
      view.status = .stopped(title: String(localized: .extensionCannotRun), detail: ExtensionLoader.runnerStoppedReason, restartable: true)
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

    // The runner has not loaded a build since it started.
    guard let contents = loaded.contents else {
      if case .running = view.status { view.status = .building }

      return show(nil)
    }

    guard contents.tabs.contains(where: { $0.id == tab }) else {
      let itemId = itemId
      // The page is in the middle of announcing to its observers.
      Task { [weak viewer] in viewer?.closeTab(itemId) }
      return
    }

    if case .built = loaded.build.result, loaded.failure == nil { view.status = .running }

    show(RunnerScene(folder: loaded.folder.path, tab: tab, window: loader.windowId(for: viewer.conversation.host)))
  }

  /// Points the host at a scene. ExtensionKit takes a new configuration only outside its own callbacks, so it waits a turn.
  private func show(_ wanted: RunnerScene?) {
    guard wanted != scene else { return }

    scene = wanted
    DispatchQueue.main.async { [self] in
      guard scene == wanted else { return }

      // A scene whose runner exited is set again from nothing, which starts it in the new runner.
      host.configuration = nil
      guard let wanted, let identity = viewer.conversation.app.extensionLoader.runnerIdentity else { return }

      host.configuration = EXHostViewController.Configuration(appExtension: identity, sceneID: wanted.id)
    }
  }

  func hostViewControllerDidActivate(_ viewController: EXHostViewController) { view.remoteActivated() }

  /// The scene ended. With an error the runner exited, so the scene is set again once the loader has a new runner; without one the
  /// tab let go of it.
  func hostViewControllerWillDeactivate(_ viewController: EXHostViewController, error: (any Error)?) {
    guard let error else { return }

    log.error("Extension tab \(self.url.absoluteString, privacy: .public) lost its scene: \(error.localizedDescription, privacy: .public)")
    scene = nil
  }
}
