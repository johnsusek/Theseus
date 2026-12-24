import AppKit

/// The applet's name and library id, from the bundle the stub runs in.
enum ShellApplet {
  static let id = Bundle.main.infoDictionary?["TheseusApplet"] as? String ?? ""
  static let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? id
}

/// Runs an applet in its own process: connects to Theseus's agent, opens the applet's windows and owns its menu bar.
@MainActor
final class ShellDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    Runner.shared.openWindow = { id in try ShellWindows.shared.open(id: id) }
    ShellClaude.shared.start()
    ShellConnection.shared.connect()
  }

  /// An applet with no window yet stays open, since AppKit also asks when a menu closes; closing its last window quits it.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { ShellWindows.shared.hasOpened }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

@_cdecl("TheseusAppletShellMain")
public func TheseusAppletShellMain() -> Int32 {
  MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = ShellDelegate()

    app.setActivationPolicy(.regular)
    ShellMenus.install()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
  }

  return 0
}
