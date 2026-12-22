import Foundation

/// What a shell tells Theseus, which also takes everything a runner sends.
@objc(AppletShellHostProtocol)
protocol AppletShellHostProtocol: AppletRunnerHostProtocol {
  /// The shell's first message, which opens the connection; Theseus builds the applet and sends `load` after it.
  func hello(reply: @escaping @Sendable () -> Void)
  /// The applet became or stopped being the active app; `frame` is its key window's, in screen coordinates, or zero with none.
  func activation(active: Bool, frame: NSRect)
  /// The person pressed the Claude button or chose its menu command in the window at `frame`.
  func showPanel(frame: NSRect)
  /// The person pressed the build banner's button.
  func fixBuild()
  /// A file dropped on one of the applet's windows, which Theseus copies into `attachments/`. Replies with the encoded
  /// TheseusAttachment, or why it was refused.
  func importAttachment(name: String, handle: FileHandle, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// The person chose a version in File > Revert To, by the id Theseus listed it under.
  func revert(to version: String)
  /// The person chose a trigger in File > Triggers, by the id Theseus listed it under.
  func chooseTrigger(_ trigger: String)
}

/// An item Theseus puts in one of the applet's File menu's submenus. Choosing it sends its id back.
struct ShellMenuItem: Codable, Equatable, Sendable {
  var id: String
  var title: String
  var subtitle: String?
  var isOn = false
  var isEnabled = true
  /// The item's tooltip, such as why a trigger cannot run.
  var help: String?
}

/// What Theseus asks of an applet's shell, which also answers everything a runner does.
@objc(AppletShellProtocol)
protocol AppletShellProtocol: AppletRunnerProtocol {
  /// The applet's new Dock icon, an icns file's bytes.
  func setIcon(_ icns: Data)
  /// Theseus is quitting, so the applet quits too. The reply comes before the applet terminates.
  func quit(reply: @escaping @Sendable () -> Void)
  /// The applet's newest sources do not build and no turn is running, which the banner says; nil takes the banner away.
  func setBuildProblem(text: String?)
  /// The applet's attachments, an encoded `[TheseusAttachment]`, sent at load and whenever they or the data files change.
  func setAttachments(applet: String, attachments: Data)
  /// File > Revert To's items, an encoded `[ShellMenuItem]`, newest version first.
  func setVersions(_ items: Data)
  /// File > Triggers' items, an encoded `[ShellMenuItem]`.
  func setTriggers(_ items: Data)
  /// Whether a trigger's run works now, which the Claude button shows.
  func setTriggerRunning(_ running: Bool)
}
