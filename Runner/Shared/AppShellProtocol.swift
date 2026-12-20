import Foundation

/// What a shell tells Theseus, which also takes everything a runner sends.
@objc(AppShellHostProtocol)
protocol AppShellHostProtocol: ExtensionRunnerHostProtocol {
  /// The shell's first message, which opens the connection; Theseus builds the app and sends `load` after it.
  func hello(reply: @escaping @Sendable () -> Void)
}

/// What Theseus asks of an app's shell, which also answers everything a runner does.
@objc(AppShellProtocol)
protocol AppShellProtocol: ExtensionRunnerProtocol {
  /// Theseus is quitting, so the app quits too. The reply comes before the app terminates.
  func setIcon(_ icns: Data)
  func quit(reply: @escaping @Sendable () -> Void)
}
