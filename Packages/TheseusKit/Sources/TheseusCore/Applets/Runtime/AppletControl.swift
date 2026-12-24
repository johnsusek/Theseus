import ClaudeWorkspace
import Foundation

/// What Theseus asks of the agent about the applets in the Dock, which the agent hosts with their conversations: an encoded `ControlCall`,
/// answered with data, why it failed, or both. Every call names an applet by its library id.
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
  /// Theseus's first message, replied to with a JSON `ControlHello`.
  case hello
  /// File > New Theseus Applet: a library entry named `name`, which the person vouches for, and its bundle, replied to with a JSON
  /// `ControlBundle` for Theseus to open.
  case make(name: String)
  /// The applet's bundle, written first when it is missing, replied to with a JSON `ControlBundle` for Theseus to open.
  case open(applet: String)
  /// Add to Dock, once Theseus moved the applet into the library: its bundle, replied to with a JSON `ControlBundle`. Given the transcript
  /// of the conversation that last showed the applet, the applet's panel forks it with `settings` and asks the fork to write CLAUDE.md.
  case dock(applet: String, transcript: String?, settings: SessionSettings)
  /// Waits up to 30 seconds for the applet's process, then until its newest sources are built and loaded. Replied to with a JSON
  /// `ControlSettled`.
  case settle(applet: String)
  /// Replaces data files as one change, in turn with the applet's own writes, and sends the applet what changed.
  case saveBatch(applet: String, changes: [ControlDataChange])
  /// The applet goes to the Trash: its process quits, and its bundle, library entry and builds go to the Trash.
  case trash(applet: String)
  /// Theseus saved the registry, so every running applet's approval and grants are read again.
  case registryChanged
}

/// An applet's library folder and its bundle, which Theseus opens itself so the applet comes to the front.
package struct ControlBundle: Codable, Sendable {
  package var folder: String
  package var bundle: String

  package init(folder: String, bundle: String) {
    self.folder = folder
    self.bundle = bundle
  }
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
  /// A turn started in an applet's conversation while none ran, or the last one ended.
  case working(Bool)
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
  /// agent in its bundle now, as after an update, once no turn runs.
  package var executable: String
  /// Whether a turn runs in any applet's conversation.
  package var isWorking: Bool

  package init(applets: [ControlStatus], executable: String, isWorking: Bool) {
    self.applets = applets
    self.executable = executable
    self.isWorking = isWorking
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
