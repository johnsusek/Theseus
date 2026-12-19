import AppKit
import ExtensionKit
import TheseusCore

/// A native artifact's Viewer tab or sidebar list: a scene of the runner showing the view from the newest build loaded there. The
/// view's code runs in the runner, so a new build replaces it there with no step here. Claude's browser tools call it a tab, as they do
/// a web page.
@MainActor
final class ExtensionPage: NSObject, ViewerPage, EXHostViewControllerDelegate {
  let id: String
  let itemId: String
  var lastUsed = 0
  let loaded: LoadedExtension
  let surface: RunnerScene.Surface
  /// The tab's or list's id; empty for the artifact's first tab.
  let item: String
  /// The tab's or list's `mount://` address.
  let url: URL
  let view: ExtensionPageView
  let loader: ExtensionLoader
  private let host = EXHostViewController()
  private let window: () -> ProjectWindowController?
  /// The scene the host shows or is starting, nil when it shows none.
  private(set) var scene: RunnerScene?
  /// The name its place gives it, such as a list's title; nil or empty leaves the artifact's name.
  var label: () -> String? = { nil }
  /// The newest build no longer declares the tab or list.
  var onGone: () -> Void = {}
  var title: String { label().flatMap { $0.isEmpty ? nil : $0 } ?? loaded.name }

  init(id: String, itemId: String, loaded: LoadedExtension, surface: RunnerScene.Surface = .tab, item: String, url: URL, loader: ExtensionLoader, window: @escaping () -> ProjectWindowController?) {
    self.id = id
    self.itemId = itemId
    self.loaded = loaded
    self.surface = surface
    self.item = item
    self.url = url
    self.loader = loader
    self.window = window
    view = ExtensionPageView(identifier: "extension-page-\(id)", remote: host.view)
    super.init()

    host.delegate = self
    host.placeholderView = NSView()
    view.onRestart = { [weak loaded, weak loader] in
      guard let loaded, let loader else { return }

      if loader.approval(of: loaded.folder) == .crashed { loader.setEnabled(true, loaded.folder) }
      if loader.runnerStopped { loader.retryRunner() }
    }
    view.onApprove = { [weak self] in self?.approve() }
    loaded.observe(self) { [weak self] in self?.refresh() }
  }

  /// Starts following the extension, once its place has set the callbacks.
  func start() { refresh() }

  /// Stops following the extension and lets go of the scene, as when the tab closes or goes cold.
  func stop() {
    loaded.stopObserving(self)
    show(nil)
  }

  /// Shows what the newest build makes of this tab or list, or why it cannot. A build that no longer declares it calls `onGone`.
  private func refresh() {
    // An artifact that is not on shows no scene, so none of its code runs for the tab. A crashed one offers Restart.
    switch loader.approval(of: loaded.folder) {
    case .unapproved:
      show(nil)
      view.status = approvalStatus
      return
    case .off:
      show(nil)
      view.status = .stopped(title: ExtensionEntry.State.off.title, detail: loader.registryNotice ?? loaded.folder.path)
      return
    case .crashed:
      show(nil)
      view.status = .crashed(detail: loaded.folder.path)
      return
    case .on:
      break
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
    guard let contents = loaded.contents, let window = window() else {
      if case .running = view.status { view.status = .building }

      return show(nil)
    }

    let mounts = surface == .tab ? contents.tabs : contents.lists
    guard let mount = surface == .tab && item.isEmpty ? mounts.first : mounts.first(where: { $0.id == item }) else {
      // The page is in the middle of announcing to its observers.
      Task { [weak self] in self?.onGone() }
      return
    }

    if case .built = loaded.build.result, loaded.failure == nil { view.status = .running }

    show(RunnerScene(folder: loaded.folder.path, surface: surface, item: mount.id, window: loader.windowId(for: window)))
  }

  /// What the manifest declares, or why it cannot open.
  private var approvalStatus: ExtensionPageView.Status {
    let manifest: LocalArtifact.Manifest

    do {
      manifest = try LocalArtifact.read(loaded.folder).manifest
    } catch {
      return .stopped(title: String(localized: .extensionCannotRun), detail: "\(loaded.folder.path)\n\(error.localizedDescription)")
    }

    let grants = manifest.grants
    guard grants.unknown.isEmpty else { return .approval(name: manifest.name, lines: [String(localized: .artifactApprovalNewer)], folder: loaded.folder.path, canOpen: false) }

    let lines = grants.capabilities.sorted { $0.rawValue < $1.rawValue }.map { capability in
      switch capability {
      case .conversations: String(localized: .artifactApprovalConversations)
      }
    }

    return .approval(name: manifest.name, lines: lines.isEmpty ? [String(localized: .artifactApprovalNothing)] : lines, folder: loaded.folder.path, canOpen: true)
  }

  /// Records the manifest as approved. The artifact's first tab then shows its first list instead when it has no tab.
  private func approve() {
    do {
      try loader.trust(loaded.folder)
    } catch {
      view.status = .stopped(title: String(localized: .extensionCannotRun), detail: error.localizedDescription)
      return
    }

    guard surface == .tab, item.isEmpty, let conversation = window()?.current else { return }

    let folder = loaded.folder

    Task {
      do {
        try await conversation.showNative(folder)
      } catch {
        log.error("Showing \(folder.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Points the host at a scene. ExtensionKit takes a new configuration only outside its own callbacks, so it waits a turn.
  private func show(_ wanted: RunnerScene?) {
    guard wanted != scene else { return }

    scene = wanted
    DispatchQueue.main.async { [self] in
      guard scene == wanted else { return }

      // A scene whose runner exited is set again from nothing, which starts it in the new runner.
      host.configuration = nil
      guard let wanted, let identity = loader.runnerIdentity else { return }

      host.configuration = EXHostViewController.Configuration(appExtension: identity, sceneID: wanted.id)
    }
  }

  func hostViewControllerDidActivate(_ viewController: EXHostViewController) { view.remoteActivated() }

  /// The scene ended. With an error the runner exited, so the scene is set again once the loader has a new runner; without one the
  /// tab let go of it.
  func hostViewControllerWillDeactivate(_ viewController: EXHostViewController, error: (any Error)?) {
    guard let error else { return }

    log.error("Extension \(self.surface.rawValue, privacy: .public) \(self.url.absoluteString, privacy: .public) lost its scene: \(error.localizedDescription, privacy: .public)")
    scene = nil
  }
}
