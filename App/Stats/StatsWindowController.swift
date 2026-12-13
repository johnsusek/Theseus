import AppKit
import SwiftUI

/// Every stat the transcripts give, in one window, so the data worth a desktop widget can be judged. It answers the Viewer menu's Reload.
final class StatsWindowController: NSWindowController, NSWindowDelegate {
  static let shared = StatsWindowController()
  private let model = StatsModel()

  private init() {
    guard let app = NSApp.delegate as? AppDelegate else { fatalError("Stats needs the app delegate") }

    let hosting = NSHostingController(rootView: StatsView(model: model, workspace: app.workspace) { app.showConversation($0) })
    hosting.sceneBridgingOptions = [.toolbars]
    let window = NSWindow(contentViewController: hosting)

    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.title = String(localized: .statsTitle)
    window.setContentSize(NSSize(width: 1000, height: 780))
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("Stats")
    super.init(window: window)
    window.delegate = self
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    model.load()
  }

  /// A window brought back after a minute reads the transcripts changed since.
  func windowDidBecomeKey(_ notification: Notification) {
    if let loadedAt = model.loadedAt, Date.now.timeIntervalSince(loadedAt) > 60 { model.load() }
  }

  func windowWillClose(_ notification: Notification) { model.release() }

  @objc func reloadViewerPage(_ sender: Any?) { model.load() }
}

extension AppDelegate {
  @objc func showStats(_ sender: Any?) { StatsWindowController.shared.showWindow(sender) }
}
