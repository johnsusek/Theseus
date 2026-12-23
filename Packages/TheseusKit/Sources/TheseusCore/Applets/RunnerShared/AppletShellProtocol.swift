import Foundation

/// What a shell tells the agent, which hosts it and also takes everything a runner sends.
@objc(AppletShellHostProtocol)
package protocol AppletShellHostProtocol: AppletRunnerHostProtocol {
  /// The shell's first message, which opens the connection; the agent builds the applet and sends `load` after it.
  func hello(reply: @escaping @Sendable () -> Void)
  /// The applet became or stopped being the active app; `frame` is its key window's, in screen coordinates, or zero with none.
  func activation(active: Bool, frame: NSRect)
  /// The person pressed the Claude button or chose its menu command in the window at `frame`.
  func showPanel(frame: NSRect)
  /// The person pressed the build banner's button.
  func fixBuild()
  /// A file dropped on one of the applet's windows, which the agent copies into `attachments/`. Replies with the encoded
  /// TheseusAttachment, or why it was refused.
  func importAttachment(name: String, handle: FileHandle, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// The person chose a version in File > Revert To, by the id the agent listed it under.
  func revert(to version: String)
  /// The person chose a trigger in File > Triggers, by the id the agent listed it under.
  func chooseTrigger(_ trigger: String)
}

/// An item the agent puts in one of the applet's File menu's submenus. Choosing it sends its id back.
package struct ShellMenuItem: Codable, Equatable, Sendable {
  package var id: String
  package var title: String
  package var subtitle: String?
  package var isOn: Bool
  package var isEnabled: Bool
  /// The item's tooltip, such as why a trigger cannot run.
  package var help: String?

  package init(id: String, title: String, subtitle: String? = nil, isOn: Bool = false, isEnabled: Bool = true, help: String? = nil) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.isOn = isOn
    self.isEnabled = isEnabled
    self.help = help
  }
}

/// What the agent asks of an applet's shell, which also answers everything a runner does.
@objc(AppletShellProtocol)
package protocol AppletShellProtocol: AppletRunnerProtocol {
  /// The applet's new Dock icon, an icns file's bytes.
  func setIcon(_ icns: Data)
  /// The applet is going to the Trash, so it quits. The reply comes before the applet terminates.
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
  /// Something the person asked for from a menu failed, such as a restore, which the applet says in an alert.
  func showProblem(message: String, detail: String)
}
