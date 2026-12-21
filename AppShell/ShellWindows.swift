import AppKit
import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// The app's windows. The first one the build declares opens with the first load; the others open from the Window menu and with
/// `theseus.openWindow(id:)`. An app that declares none gets one window showing its first Viewer tab. A new build swaps the views of
/// open windows, and a window it no longer declares closes.
@MainActor
final class ShellWindows: NSObject, NSWindowDelegate {
  static let shared = ShellWindows()

  /// One window the build declares, with the scene its view comes from.
  struct Entry {
    var id: String
    var title: String
    var scene: RunnerScene
  }

  /// Every window of the app shares one context, which has no project.
  static let context = "app"

  private var artifact: String?
  private var windows: [String: NSWindow] = [:]
  private var hasOpened = false

  var declared: [Entry] {
    guard let artifact, let running = Runner.shared.extensions[artifact] else { return [] }

    if !running.windows.isEmpty {
      return running.windows.map { Entry(id: $0.mount.id, title: $0.mount.title, scene: RunnerScene(artifact: artifact, surface: .window, item: $0.mount.id, window: Self.context, page: "")) }
    }

    return running.tabs.prefix(1).map { Entry(id: "", title: $0.mount.title, scene: RunnerScene(artifact: artifact, surface: .tab, item: $0.mount.id, window: Self.context, page: "")) }
  }

  func isOpen(_ id: String) -> Bool { windows[id] != nil }

  func loaded(artifact: String) {
    self.artifact = artifact
    let declared = declared

    for (id, window) in windows where !declared.contains(where: { $0.id == id }) { window.close() }

    guard !hasOpened, let first = declared.first else { return }

    hasOpened = true
    show(first)
    NSApp.activate()
  }

  func open(id: String) throws {
    guard let entry = declared.first(where: { $0.id == id }) else { throw RunnerFailure(description: "The app declares no window with the id \(id).") }

    show(entry)
  }

  func window(showing scene: String) throws -> NSWindow {
    guard let entry = declared.first(where: { $0.scene.id == scene }), let window = windows[entry.id] else { throw RunnerFailure(description: "The window is not open.") }

    return window
  }

  func show(_ entry: Entry) {
    if let window = windows[entry.id] { return window.makeKeyAndOrderFront(nil) }

    let hosting = NSHostingController(rootView: ShellRoot(scene: entry.scene))
    let window = NSWindow(contentViewController: hosting)
    let autosave = "\(ShellApp.id).\(entry.id.isEmpty ? "main" : entry.id)"

    // The window's title and toolbar come from the view's navigationTitle and toolbar, so the shell sets no title of its own.
    hosting.sceneBridgingOptions = [.title, .toolbars]
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.setContentSize(NSSize(width: 760, height: 480))

    if !window.setFrameUsingName(autosave) { window.center() }

    window.setFrameAutosaveName(autosave)
    windows[entry.id] = window
    window.makeKeyAndOrderFront(nil)
    warmUp(entry.scene.id)

    // A title set before the first frame hides the view's own navigationTitle until it changes, so the window's title is filled in
    // only when the view gave none. Laying the view out now lets the bridge set its title first, since the main queue's next turn can
    // come before the window's first display.
    window.contentView?.layoutSubtreeIfNeeded()
    DispatchQueue.main.async {
      if window.title.isEmpty { window.title = entry.title.isEmpty ? ShellApp.name : entry.title }
    }
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }

    windows = windows.filter { $0.value !== window }
  }

  private var warmed = false

  /// The first read of a window's elements takes seconds while accessibility switches on, so it happens once the first window shows.
  private func warmUp(_ scene: String) {
    guard !warmed else { return }

    warmed = true
    Task {
      do {
        try await Task.sleep(for: .seconds(1))
        _ = try await SceneTools.tools(for: scene).act(.read)
      } catch {
        ShellConnection.shared.note("Accessibility warm-up failed: \(error)")
      }
    }
  }
}

/// A window's view from the newest build, with the app's context, links routed through Theseus and the save status the runner draws.
struct ShellRoot: View {
  let scene: RunnerScene

  var body: some View {
    Group { view }
      .background(SceneAnchor(scene: scene.id))
      .safeAreaInset(edge: .top, spacing: 0) {
        if let problem = ShellClaude.shared.buildProblem { ShellBuildBanner(problem: problem) }
      }
      .toolbar {
        ToolbarItem(placement: .primaryAction) { ShellClaudeButton() }
      }
      .modifier(ShellDrop())
      .frame(minWidth: 320, minHeight: 200)
  }

  @ViewBuilder private var view: some View {
    if let running = Runner.shared.extensions[scene.artifact], let content = running.content(for: scene) {
      let context = Runner.shared.context(for: scene.artifact, window: scene.window)

      // The sandbox denies opening URLs, so `Link` and `openURL` go through Theseus.
      content
        .environment(\.theseus, context)
        .environment(\.openURL, OpenURLAction { url in
          context.open(url)
          return .handled
        })
        .id(running.generation)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
          ArtifactSaveStatus(data: Runner.shared.data(for: scene.artifact))
        }
    }
  }
}
