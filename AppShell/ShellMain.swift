import AppKit

/// The app's name and library id, from the bundle the stub runs in.
enum ShellApp {
  static let id = Bundle.main.infoDictionary?["TheseusApp"] as? String ?? ""
  static let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? id
}

/// Runs an app in its own process: connects to Theseus, opens the app's windows and owns its menu bar.
@MainActor
final class ShellDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    Runner.shared.openWindow = { id in try ShellWindows.shared.open(id: id) }
    ShellClaude.shared.start()
    ShellConnection.shared.connect()
  }

  /// An app with no window yet stays open; closing its last window quits it.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

@_cdecl("TheseusAppShellMain")
public func TheseusAppShellMain() -> Int32 {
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
