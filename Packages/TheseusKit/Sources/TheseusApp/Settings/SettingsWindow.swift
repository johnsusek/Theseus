import AppKit
import SwiftUI

/// The Settings window: the servers whose models a new conversation can run on.
public final class SettingsWindowController: NSWindowController {
  public init(services: AppServices) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    super.init(window: window)

    let host = NSHostingController(rootView: ModelsPane(services: services))
    // The window sizes the pane, never the other way.
    host.sizingOptions = []
    host.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = host
    window.title = String(localized: .settingsModels)
    window.contentMinSize = NSSize(width: 620, height: 400)
    window.tabbingMode = .disallowed
    window.isRestorable = false
    window.isReleasedWhenClosed = false
    window.center()
    window.setFrameAutosaveName("SettingsModels")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SettingsWindowController is built in code") }
}
