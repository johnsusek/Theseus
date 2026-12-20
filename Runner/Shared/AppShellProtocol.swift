import Foundation

/// What a shell tells Theseus, which also takes everything a runner sends.
@objc(AppShellHostProtocol)
protocol AppShellHostProtocol: ExtensionRunnerHostProtocol {
  /// The shell's first message, which opens the connection; Theseus builds the app and sends `load` after it.
  func hello(reply: @escaping @Sendable () -> Void)
  /// A file dropped on one of the app's windows, which Theseus copies into `attachments/`. Replies with the encoded
  /// TheseusAttachment, or why it was refused.
  func importAttachment(name: String, handle: FileHandle, reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// What Theseus asks of an app's shell, which also answers everything a runner does.
@objc(AppShellProtocol)
protocol AppShellProtocol: ExtensionRunnerProtocol {
  /// Theseus is quitting, so the app quits too. The reply comes before the app terminates.
  func setIcon(_ icns: Data)
  func quit(reply: @escaping @Sendable () -> Void)
  /// The app's attachments, an encoded `[TheseusAttachment]`, sent at load and whenever they or the data files change.
  func setAttachments(folder: String, attachments: Data)
}
