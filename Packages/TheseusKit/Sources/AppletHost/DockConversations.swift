import ClaudeWorkspace
import Foundation
import TheseusCore

/// What happens to an applet in the Dock that its Claude conversations follow.
package enum DockEvent: Sendable {
  /// Its process connected or ended.
  case connected, ended
  /// It became or stopped being the active app; `frame` is its key window's, zero when it reported none.
  case activation(active: Bool, frame: CGRect)
  /// The person pressed its Claude button in the window at `frame`, or it has no sources yet and so nothing else to show.
  case showPanel(frame: CGRect?)
  /// The person pressed the build banner's button, which shows these errors.
  case fixBuild(String)
  /// The person chose a trigger that waits for approval in File > Triggers, by its file's path.
  case approveTrigger(String)
  /// A file dropped on one of its windows was copied in, at this path in its folder.
  case imported(String)
}

/// The agent's side of the Dock applets' conversations, their panels and their bundles. The host tells it what happens to each applet,
/// and hands it Theseus's commands and the requests of an applet's code that act on its conversations. Theseus opens the bundles these
/// commands return, so the applet comes to the front.
@MainActor
package protocol DockConversations: AnyObject {
  func handle(_ event: DockEvent, of folder: URL)
  /// File > New Theseus Applet: a library entry named `name` and its bundle.
  func make(named name: String) async throws -> ControlBundle
  /// The applet's bundle, written first when it is missing.
  func open(_ folder: URL) async throws -> ControlBundle
  /// Add to Dock, once Theseus moved the applet into the library: its bundle. Given the transcript of the conversation that last showed
  /// the applet, the panel forks that conversation with `settings` and sends the dock prompt.
  func dock(_ folder: URL, forking transcript: URL?, settings: SessionSettings) async throws -> ControlBundle
  /// `insertIntoPrompt(_:)` from the applet's code, once the person clicked or typed in it.
  func insertIntoPrompt(_ text: String, in folder: URL) throws
}
