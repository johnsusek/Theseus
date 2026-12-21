import AppKit
import ClaudeWorkspace
import TheseusCore

/// Finds, opens and lists the project windows and their conversations, for code that works across windows. The app delegate fulfils it.
@MainActor
protocol AppWindows: AnyObject {
  /// The open project windows, observable through `keepCurrent`.
  var all: [ProjectWindowController] { get }
  /// Every conversation open in a project window, the quick conversation or an app's panel.
  var conversations: [ConversationController] { get }
  /// The projects shown in a window.
  var openProjects: [URL] { get }
  /// The projects Open Recent lists, most recently opened first.
  var recentProjects: [ProjectEntry] { get }
  func conversation(for session: Session) -> ConversationController?
  /// The frontmost window showing the project.
  func window(for project: URL) -> ProjectWindowController?
  /// Brings the session's conversation forward where it is open, or shows it in `preferred`, the project's front window, or a new window.
  func showConversation(_ session: Session, in preferred: ProjectWindowController?)
  /// Shows the session in a new window, moving its conversation there when it is open elsewhere.
  func showConversationInNewWindow(_ session: Session)
  /// Brings `preferred` forward when it shows the project, else the project's front window, or opens one.
  @discardableResult func showProject(at url: URL, preferring preferred: ProjectWindowController?) -> ProjectWindowController
  /// A new window of `project`, showing `session`'s conversation or a blank one.
  @discardableResult func openWindow(for project: URL, session: Session?) -> ProjectWindowController
  /// Opens a blank conversation in `folder`, in the project's front window when it has one.
  func openConversation(in folder: URL)
  /// A blank conversation in the last project, or the Open panel.
  func newConversation()
  /// Saves the open windows for the next launch.
  func saveWindows()
  /// A project window closed, and its conversations with it.
  func closed(_ host: ProjectWindowController)
}

extension AppWindows {
  func showConversation(_ session: Session) { showConversation(session, in: nil) }

  @discardableResult func showProject(at url: URL) -> ProjectWindowController { showProject(at: url, preferring: nil) }

  @discardableResult func openWindow(for project: URL) -> ProjectWindowController { openWindow(for: project, session: nil) }
}

/// The menu commands the app answers when no window takes them, which the app delegate implements. Menus and controls name these
/// selectors and leave the target to the responder chain.
@MainActor @objc
protocol AppActions {
  func showSettings(_ sender: Any?)
  func showProjects(_ sender: Any?)
  func newConversation(_ sender: Any?)
  func showQuickConversation(_ sender: Any?)
  func newTheseusApp(_ sender: Any?)
  func openApp(_ sender: NSMenuItem)
  func openProject(_ sender: Any?)
  func showProject(_ sender: NSMenuItem)
  func closeTabOrWindow(_ sender: Any?)
  func editBookmarks(_ sender: Any?)
  func togglePauseAllTriggers(_ sender: Any?)
  func answerRow(_ sender: NSControl)
  func increaseTranscriptFontSize(_ sender: Any?)
  func decreaseTranscriptFontSize(_ sender: Any?)
  func resetTranscriptFontSize(_ sender: Any?)
  func increaseImageSize(_ sender: Any?)
  func decreaseImageSize(_ sender: Any?)
  func resetImageSize(_ sender: Any?)
}
