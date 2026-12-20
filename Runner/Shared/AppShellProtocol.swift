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
  /// A file dropped on one of the app's windows, which Theseus copies into `attachments/`. Replies with the encoded
  /// TheseusAttachment, or why it was refused.
  func importAttachment(name: String, handle: FileHandle, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// The person chose a version in File > Revert To, by the id Theseus listed it under.
  func revert(to version: String)
  /// The person chose a trigger in File > Triggers, by the id Theseus listed it under.
  func chooseTrigger(_ trigger: String)
}

/// An item Theseus puts in one of the app's File menu's submenus. Choosing it sends its id back.
struct ShellMenuItem: Codable, Equatable, Sendable {
  var id: String
  var title: String
  var subtitle: String?
  var isOn = false
  var isEnabled = true
  /// The item's tooltip, such as why a trigger cannot run.
  var help: String?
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
  /// The app's attachments, an encoded `[TheseusAttachment]`, sent at load and whenever they or the data files change.
  func setAttachments(artifact: String, attachments: Data)
  /// File > Revert To's items, an encoded `[ShellMenuItem]`, newest version first.
  func setVersions(_ items: Data)
  /// File > Triggers' items, an encoded `[ShellMenuItem]`.
  func setTriggers(_ items: Data)
  /// Whether a trigger's run works now, which the Claude button shows.
  func setTriggerRunning(_ running: Bool)
}
