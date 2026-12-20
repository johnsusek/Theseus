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
  private let scenePage = UUID().uuidString
  private var isStarted = false
  private var computerClipboard: (scene: RunnerScene, version: Int, text: String)?
  private let window: () -> ProjectWindowController?
  /// The scene the host shows or is starting, nil when it shows none.
  private(set) var scene: RunnerScene?
  /// The name its place gives it, such as a list's title; nil or empty leaves the artifact's name.
  var label: () -> String? = { nil }
  /// The newest build no longer declares the tab or list.
  var onGone: () -> Void = {}
  var title: String { label().flatMap { $0.isEmpty ? nil : $0 } ?? loaded.name }
  var toolLabel: String { loader.isVouched(loaded.folder) ? "\(title)  \(url.absoluteString)" : "App \(loaded.id)" }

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
    view.onRestart = { [weak self, weak loaded, weak loader] in
      guard let loaded, let loader, loader.approval(of: loaded.folder) == .crashed else { return }

      loader.setEnabled(true, loaded.folder, window: self?.window()?.window)
    }
    view.onApprove = { [weak self] in self?.approve() }
    view.onVouch = { [weak self, weak loaded, weak loader] in
      guard let loaded, let loader else { return }

      loader.vouch(for: loaded.folder, window: self?.window()?.window)
    }
    view.onPresentationChange = { [weak self] in self?.presentationChanged() }
    view.onInput = { [weak self] in
      guard let self, let scene else { return }

      loaded.lastInput[scene.window] = .now
    }
    view.onClipboard = { [weak self] action in self?.clipboard(action) }
    loaded.observe(self) { [weak self] in self?.refresh() }
  }

  /// Starts following the extension, once its place has set the callbacks.
  func start() {
    isStarted = true
    loader.attach(loaded)
    presentationChanged()
    refresh()
  }

  /// Stops following the extension and lets go of the scene, as when the tab closes or goes cold.
  func stop() {
    isStarted = false
    loaded.visiblePages.remove(ObjectIdentifier(self))
    loaded.stopObserving(self)
    loader.detach(loaded)
    show(nil)
  }

  private func presentationChanged() {
    guard isStarted else { return }

    let page = ObjectIdentifier(self)
    guard view.isPresented else {
      loaded.visiblePages.remove(page)
      return
    }

    loaded.visiblePages.insert(page)
    Task { [weak self] in
      guard let self, isStarted, view.isPresented else { return }

      loader.wake(loaded)
    }
  }

  /// Shows what the newest build makes of this tab or list, or why it cannot. A build that no longer declares it calls `onGone`.
  private func refresh() {
    let approval = loader.approval(of: loaded.folder)

    view.vouchIsStale = surface == .tab && approval == .on && loader.vouchIsStale(loaded.folder)

    // An artifact that is not on shows no scene, so none of its code runs for the tab. A crashed one offers Restart.
    switch approval {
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

    if loaded.capacityLimited {
      show(nil)
      view.status = .stopped(title: String(localized: .extensionRunnersBusy), detail: String(localized: .extensionRunnersBusyDetail))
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

    show(RunnerScene(artifact: loaded.id, surface: surface, item: mount.id, window: loader.windowId(for: window), page: scenePage))
  }

  /// What the manifest declares, or why it cannot open.
  private var approvalStatus: ExtensionPageView.Status {
    let data: Data
    let manifest: LocalArtifact.Manifest

    do {
      data = try LocalArtifact.manifestData(in: loaded.folder)
      manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: data)
    } catch {
      return .stopped(title: String(localized: .extensionCannotRun), detail: "\(loaded.folder.path)\n\(error.localizedDescription)")
    }

    let source: AppSource?

    do {
      source = try AppSource.read(appFolder: loaded.folder)
    } catch {
      return .stopped(title: String(localized: .extensionCannotRun), detail: "\(loaded.folder.path)\n\(error.localizedDescription)")
    }

    let grants = manifest.grants
    let from = source.map { [$0.approvalDescription] } ?? []
    let reason = loader.approved(loaded.folder) == nil ? String(localized: .artifactApprovalReason) : String(localized: .artifactApprovalReasonChanged)

    // An app from a link can never be vouched for, so its page has no checkbox. Another starts checked only while it is vouched for.
    let vouch = source == nil ? loader.isVouched(loaded.folder) : nil

    if source != nil, grants.allows(.conversations) {
      return .approval(name: manifest.name, lines: from + [String(localized: .artifactApprovalLinkedConversations)], reason: reason, folder: loaded.folder.path, manifestHash: nil, vouch: nil)
    }

    guard grants.unknown.isEmpty else { return .approval(name: manifest.name, lines: from + [String(localized: .artifactApprovalNewer)], reason: reason, folder: loaded.folder.path, manifestHash: nil, vouch: nil) }

    let lines = loader.approvalLines(for: loaded.folder, grants: grants) + [loader.sidebarApprovalLine(for: loaded.folder)]
    return .approval(name: manifest.name, lines: from + lines, reason: reason, folder: loaded.folder.path, manifestHash: LocalArtifact.hash(data), vouch: vouch)
  }

  /// Records the manifest as approved, and the user's vouch when the checkbox is on. The artifact's first tab then shows its first list
  /// instead when it has no tab.
  private func approve() {
    guard case .approval(_, _, _, _, let hash?, let vouch) = view.status else { return }

    let current = approvalStatus

    guard view.status == current else {
      view.status = current
      return
    }

    do {
      try loader.trust(loaded.folder, expectedHash: hash, vouch: vouch != nil && view.vouchChecked)
    } catch is ExtensionLoader.ManifestChanged {
      view.status = approvalStatus
      return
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

  /// Runs Copy, Cut or Paste for the app's focused text field, since the runner's sandbox keeps it off the clipboard.
  private func clipboard(_ action: ExtensionPageView.ClipboardAction) {
    Task {
      do {
        try await performClipboard(action)
      } catch {
        log.error("\(String(describing: action), privacy: .public) in \(self.loaded.folder.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func performClipboard(_ action: ExtensionPageView.ClipboardAction, computer: Bool = false) async throws {
    guard let scene, loader.approval(of: loaded.folder) == .on, !computer || loader.isVouched(loaded.folder) else {
      throw ToolFailure("The app cannot use the clipboard.")
    }

    let runner = try loader.runner(for: loaded.folder)
    let pasteboard = NSPasteboard.general

    switch action {
    case .copy, .cut:
      guard let text = try await runner.act(.copySelection(cut: action == .cut), on: scene).value,
            !text.isEmpty, text.utf8.count <= RunnerContents.clipboardLimit else {
        throw ToolFailure("Select up to 64 KB of text to copy.")
      }

      guard self.scene == scene, loader.approval(of: loaded.folder) == .on, !computer || loader.isVouched(loaded.folder) else {
        throw ToolFailure("The app cannot use the clipboard.")
      }

      pasteboard.clearContents()
      guard pasteboard.setString(text, forType: .string) else { throw ToolFailure("The clipboard could not be written.") }

      computerClipboard = computer ? (scene, pasteboard.changeCount, text) : nil

      if action == .cut {
        guard try await runner.act(.deleteSelection(matching: text), on: scene).value == "deleted" else {
          throw ToolFailure("The selection changed after it was copied.")
        }
      }
    case .paste:
      let insertedText: String?

      if computer {
        guard let copy = computerClipboard, copy.scene == scene, copy.version == pasteboard.changeCount else {
          throw ToolFailure("Use the computer tool to copy text from this app before pasting.")
        }

        insertedText = copy.text
      } else {
        insertedText = pasteboard.string(forType: .string)
      }

      guard let text = insertedText, !text.isEmpty, text.utf8.count <= RunnerContents.clipboardLimit else {
        throw ToolFailure("The clipboard must contain up to 64 KB of text.")
      }

      guard try await runner.act(.insert(text), on: scene).value == "inserted" else { throw ToolFailure("Focus an editable text field to paste.") }
    }
  }

  /// Points the host at a scene. ExtensionKit takes a new configuration only outside its own callbacks, so it waits a turn.
  private func show(_ wanted: RunnerScene?) {
    guard wanted != scene else { return }

    computerClipboard = nil
    scene = wanted
    if wanted != nil { loaded.lastShown = .now }

    DispatchQueue.main.async { [self] in
      guard scene == wanted else { return }

      // A scene whose runner exited is set again from nothing, which starts it in the new runner.
      host.configuration = nil
      guard let wanted, let identity = loader.identity(of: loaded.folder) else { return }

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


extension AppGrants {
  /// A line per capability, those in `new` marked as new.
  func approvalLines(marking new: Set<AppCapability>) -> [String] {
    let lines = capabilities.sorted { $0.rawValue < $1.rawValue }.map { capability in
      let line = switch capability {
      case .conversations: String(localized: .artifactApprovalConversations)
      case .open: String(localized: .artifactApprovalLinks)
      case .fetch: String(localized: .artifactApprovalFetch(hosts: hosts.isEmpty ? "-" : hosts.formatted(.list(type: .and))))
      case .ask: String(localized: .artifactApprovalAsk)
      }

      return new.contains(capability) ? String(localized: .artifactApprovalNew(line: line)) : line
    }

    return lines.isEmpty ? [String(localized: .artifactApprovalNothing)] : lines
  }
}

extension ExtensionLoader {
  /// Each recorded list title is quoted and cut to 40 characters, so none reads as a sentence of the page.
  func sidebarApprovalLine(for folder: URL) -> String {
    let titles = knownSidebarTitles(of: folder).map { String(localized: .artifactApprovalSidebarTitle(title: String($0.prefix(40)))) }
    guard !titles.isEmpty else { return String(localized: .artifactApprovalSidebarMayAdd) }

    return String(localized: .artifactApprovalSidebarKnown(titles: titles.formatted(.list(type: .and))))
  }
}
