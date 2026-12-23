import Foundation

/// What Theseus asks of the agent about the applets in the Dock, which the agent hosts: an encoded `ControlCall`, answered with data, why
/// it failed, or both. Every call names an applet by its library id.
@objc(AppletControlProtocol)
package protocol AppletControlProtocol {
  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// What the agent tells Theseus over the same connection: an encoded `ControlEvent`.
@objc(AppletControlEventsProtocol)
package protocol AppletControlEventsProtocol {
  func post(_ event: Data)
}

package enum ControlCall: RunnerMessage {
  /// Theseus's first message, replied to with a JSON `ControlHello`. The events that waited for Theseus follow it.
  case hello
  /// A turn runs in one of the applet's conversations, or the last one ended. While held, saved sources build only on `settle`.
  case hold(applet: String, held: Bool)
  /// Waits up to 30 seconds for the applet's process, then until its newest sources are built and loaded, building held sources with
  /// `evenIfHeld`. Replied to with a JSON `ControlSettled`.
  case settle(applet: String, evenIfHeld: Bool)
  /// Runs one of Claude's tools on a scene of the applet, replied to with a JSON `RunnerAnswer`.
  case act(applet: String, scene: String, action: RunnerAction)
  /// The lines the applet logged, the newest last, then the compiler's output when its newest sources do not build, as a JSON `[String]`.
  case console(applet: String)
  /// What the applet's kit found in the collections its views read, a JSON AppletLoadReport.
  case loadReport(applet: String)
  /// Replaces data files as one change, in turn with the applet's own writes, and sends the applet what changed.
  case saveBatch(applet: String, changes: [ControlDataChange])
  /// Saves the applet's folder as a version when it changed since the last.
  case commit(applet: String, message: String, prompt: String?)
  /// Puts the folder back as it was before the turn of the first of `prompts`, message uuids in turn order, that saved a version.
  case restore(applet: String, prompts: [String])
  /// Copies the file at `path` into the applet's attachments, replied to with a JSON `ControlAttachment`.
  case importAttachment(applet: String, path: String)
  /// The applet's Dock tile shows `icns` from now on.
  case setIcon(applet: String, icns: Data)
  /// Whether a trigger's run works in the applet now, which its Claude button shows.
  case setTriggerRunning(applet: String, running: Bool)
  /// The applet goes to the Trash: its process quits and the agent forgets it.
  case remove(applet: String)
  /// Theseus saved the registry, so every running applet's approval and grants are read again.
  case registryChanged
}

/// One data file of a batch: what it holds afterwards, nil to remove it, and what it held before, nil when it was not there.
package struct ControlDataChange: Codable, Sendable {
  package var name: String
  package var data: Data?
  package var expected: Data?

  package init(name: String, data: Data?, expected: Data?) {
    self.name = name
    self.data = data
    self.expected = expected
  }
}

package enum ControlEvent: RunnerMessage {
  /// An applet's process connected or ended, came to the front or left it, or its build changed state.
  case status(ControlStatus)
  /// The person pressed the applet's Claude button in the window at `frame`, or the applet has no sources yet and so nothing else to show.
  case showPanel(applet: String, frame: CGRect?)
  /// The person pressed the build banner's button, which shows `problem`.
  case fixBuild(applet: String, problem: String)
  /// The person chose a trigger that waits for approval in File > Triggers.
  case approveTrigger(applet: String, path: String)
  /// Files dropped on the applet's windows were copied in, at these paths in its folder.
  case imported(applet: String, paths: [String])
}

/// One applet in the Dock as the agent runs it.
package struct ControlStatus: Codable, Equatable, Sendable {
  package enum Build: String, Codable, Sendable {
    /// Nothing runs: no process, or no sources.
    case idle
    case building, failed, running
  }

  package var applet: String
  package var isConnected: Bool
  package var isActive: Bool
  /// The applet's key window, in screen coordinates, or zero with none.
  package var frame: CGRect
  package var build: Build

  package init(applet: String, isConnected: Bool, isActive: Bool, frame: CGRect, build: Build) {
    self.applet = applet
    self.isConnected = isConnected
    self.isActive = isActive
    self.frame = frame
    self.build = build
  }
}

package struct ControlHello: Codable, Sendable {
  /// Every applet whose process is connected.
  package var applets: [ControlStatus]
  /// The stamp of the agent's executable as it was when the agent started. Theseus restarts an agent whose stamp is not that of the
  /// agent in its bundle now, as after an update.
  package var executable: String

  package init(applets: [ControlStatus], executable: String) {
    self.applets = applets
    self.executable = executable
  }

  /// A file's number and modification time, empty while it is missing or being replaced.
  package static func stamp(ofExecutable path: String) -> String {
    var info = stat()
    guard stat(path, &info) == 0 else { return "" }

    return "\(info.st_ino) \(info.st_mtimespec.tv_sec)"
  }
}

/// What came of `settle`: the build the applet runs now, and the compiler's errors when the newest sources failed and an older build runs.
package struct ControlSettled: Codable, Sendable {
  /// The manifest's name.
  package var name: String
  package var contents: RunnerContents
  /// Empty when the newest sources built.
  package var errors: String

  package init(name: String, contents: RunnerContents, errors: String) {
    self.name = name
    self.contents = contents
    self.errors = errors
  }
}

package struct ControlAttachment: Codable, Sendable {
  /// The copy's path inside the applet's folder.
  package var path: String
  package var isImage: Bool

  package init(path: String, isImage: Bool) {
    self.path = path
    self.isImage = isImage
  }
}

extension [CompilerDiagnostic] {
  /// The compiler's errors as tool text, file:line first.
  package var toolText: String {
    map { error in (error.file.map { "\($0.path)\(error.line.map { ":\($0)" } ?? ""): " } ?? "") + error.message }.joined(separator: "\n")
  }
}
