import Foundation

/// What a shell tells Theseus, which also takes everything a runner sends.
@objc(AppShellHostProtocol)
protocol AppShellHostProtocol: ExtensionRunnerHostProtocol {
  /// The shell's first message, which opens the connection; Theseus builds the app and sends `load` after it.
  func hello(reply: @escaping @Sendable () -> Void)
  /// The app became or stopped being the active app; `frame` is its key window's, in screen coordinates, or zero with none.
  func activation(active: Bool, frame: NSRect)
  /// The person pressed the Claude button or chose its menu command in the window at `frame`.
  func showPanel(frame: NSRect)
  /// The person pressed the build banner's button.
  func fixBuild()
}

/// What Theseus asks of an app's shell, which also answers everything a runner does.
@objc(AppShellProtocol)
protocol AppShellProtocol: ExtensionRunnerProtocol {
  /// The app's new Dock icon, an icns file's bytes.
  func setIcon(_ icns: Data)
  /// Theseus is quitting, so the app quits too. The reply comes before the app terminates.
  func quit(reply: @escaping @Sendable () -> Void)
  /// The app's newest sources do not build and no turn is running, which the banner says; nil takes the banner away.
  func setBuildProblem(text: String?)
}
