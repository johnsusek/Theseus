import AppKit

/// Window > Single Window: one project window on screen at a time. A project coming forward takes the place, size and layout of the
/// window on screen, which hides with its conversations, Viewer and terminals intact until its project comes forward again. Hidden
/// windows never show otherwise: closing the window on screen leaves none, turning the mode off leaves them hidden, and a relaunch
/// drops them.
extension AppDelegate {
  private static let singleWindowKey = "SingleWindow"
  var isSingleWindow: Bool { UserDefaults.standard.bool(forKey: Self.singleWindowKey) }

  /// Turning it on hides every project window but the front one.
  @objc func toggleSingleWindow(_ sender: Any?) {
    let isOn = !isSingleWindow
    let front = NSApp.orderedWindows.lazy.compactMap { window in self.windows.first { $0.window === window } }.first

    UserDefaults.standard.set(isOn, forKey: Self.singleWindowKey)
    guard isOn else { return }

    for host in windows where host !== front { host.hide() }
  }
}

extension ProjectWindowController {
  /// In single-window mode, the other project window on screen.
  var shownOther: ProjectWindowController? {
    guard app.isSingleWindow, !isQuick else { return nil }

    return app.windows.first { $0 !== self && $0.window?.isVisible == true }
  }

  /// Brings the window forward, in single-window mode in place of the one on screen.
  func bringForward() {
    guard let shown = shownOther else {
      hiddenAt = nil
      window?.isExcludedFromWindowsMenu = false
      return window?.makeKeyAndOrderFront(nil) ?? ()
    }

    take(placeOf: shown)
    shown.hide()
  }

  /// Comes forward where `other` is, with its sidebar, Viewer, Activity panel and bottom panel shown or hidden as there and at the same sizes. A bottom
  /// panel with no rows stays hidden, since showing it would open a terminal.
  func take(placeOf other: ProjectWindowController) {
    guard let window, let frame = other.window?.frame else { return }

    if let current, showsViewer != other.showsViewer {
      if other.showsViewer { current.viewer.show() } else { current.viewer.hide() }
    }

    if stacksViewer != other.stacksViewer { stacksViewer = other.stacksViewer }

    setShowsActivity(other.showsActivity, resizing: false)

    if panel.isShown != other.panel.isShown, panel.isShown || !panel.rows.list.isEmpty { panel.toggle(in: current?.folder ?? project) }

    hiddenAt = nil
    window.isExcludedFromWindowsMenu = false
    window.setFrame(frame, display: false)
    // Laid out before it shows, so the sidebar and divider do not jump on screen.
    split.matchSidebar(of: other.split)
    split.slot.viewerSplit.matchDivider(of: other.split.slot.viewerSplit)
    window.displayIfNeeded()
    // The swap is one window replacing another in place, so neither gets the document window's zoom in or fade out.
    window.animationBehavior = .none
    window.makeKeyAndOrderFront(nil)
    window.animationBehavior = .documentWindow
  }

  /// Orders the window out and leaves it out of the Window menu, keeping everything in it.
  func hide() {
    guard let window else { return }

    hiddenAt = .now
    window.isExcludedFromWindowsMenu = true
    window.animationBehavior = .none
    window.orderOut(nil)
    window.animationBehavior = .documentWindow
  }
}
