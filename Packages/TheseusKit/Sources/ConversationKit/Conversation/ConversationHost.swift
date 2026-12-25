import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// What a conversation needs from the window that shows it, in place of reaching into the app: a Theseus project window, or an
/// applet's panel. The extension gives each optional member its value for a host without the feature, nil or nothing.
@MainActor
package protocol ConversationHost: AnyObject {
  var project: URL { get }
  var window: NSWindow? { get }
  /// The conversation on screen.
  var current: ConversationController? { get }
  var workspace: Workspace { get }
  var drafts: Drafts { get }
  var attachedPaths: AttachedPaths { get }
  var modelServers: ModelServerCatalog { get }
  /// The plan limits the prompt's usage gauge draws.
  var planMeter: PlanMeter { get }
  /// The sessions the history page lists.
  var historySessions: [Session] { get }
  /// The transcript level of the conversations in `folder` that picked none of their own.
  func transcriptLevel(in folder: URL) -> TranscriptLevel
  /// Shows `session`'s conversation where it is open, else in a window of its project, this host's first when `here`.
  func showConversation(_ session: Session, here: Bool)
  /// Shows a page or file that a link or card in `conversation` names.
  func open(_ target: ViewerTarget, for conversation: ConversationController)
  /// Asks before Claude starts in a folder the CLI has not trusted, and throws `TrustDeclined` when the person says no.
  func confirmTrust(_ folder: URL) async throws
  func markRead(_ session: Session) throws

  // Optional.

  /// The Viewer beside `conversation`.
  func makeViewer(for conversation: ConversationController) -> (any ConversationViewer)?
  /// The commands on a file that `transcript`, showing `conversation`, names in its file links, file rows and sent files.
  func fileItems(for transcript: TranscriptView, of conversation: ConversationController) -> ((URL) -> [NSMenuItem])?
  /// The Conversation menu's Move to Folder items.
  var folderMenuItems: [NSMenuItem]? { get }
  /// Runs a code block's command in a terminal in `folder`, and hands back its output and exit status when it ends.
  var runCommand: ((_ command: String, _ folder: URL, _ finished: @escaping (_ output: String, _ status: Int32?) -> Void) -> Void)? { get }
  /// Shows the output of the background command that the tool call with this id started.
  var showShell: ((_ toolUseId: String) -> Void)? { get }
  /// Copies a file attached to the prompt into `folder`, for a session that reads only its folder.
  var importAttachment: ((_ url: URL, _ folder: URL) async throws -> ControlAttachment)? { get }
  /// Puts the folder back as it was before the turn of the first of `prompts`, after an edit rewound the conversation.
  var restoreFolder: ((_ prompts: [String]) async throws -> Void)? { get }
  /// A blank conversation's placeholder in place of the usual one.
  var blankPlaceholder: String? { get }
  /// Whether the prompt row offers the permission mode.
  var picksMode: Bool { get }
  /// Whether a blank conversation shows the handoffs at the roots of its project and added folders.
  var showsStartScreen: Bool { get }
  /// The starred prompts, which a prompt's star and menu item toggle and the start screen offers; nil for a host without them.
  var favoritePrompts: FavoritePrompts? { get }
  /// The bookmarks whose commands the start screen offers, and whose Remove Bookmark it carries out; nil for a host without them.
  var commandBookmarks: BookmarkStore? { get }
  /// The session a relaunch would reopen the conversation with changed.
  func restorableSessionChanged()
}

package extension ConversationHost {
  func makeViewer(for conversation: ConversationController) -> (any ConversationViewer)? { nil }
  func fileItems(for transcript: TranscriptView, of conversation: ConversationController) -> ((URL) -> [NSMenuItem])? { nil }
  var folderMenuItems: [NSMenuItem]? { nil }
  var runCommand: ((_ command: String, _ folder: URL, _ finished: @escaping (_ output: String, _ status: Int32?) -> Void) -> Void)? { nil }
  var showShell: ((_ toolUseId: String) -> Void)? { nil }
  var importAttachment: ((_ url: URL, _ folder: URL) async throws -> ControlAttachment)? { nil }
  var restoreFolder: ((_ prompts: [String]) async throws -> Void)? { nil }
  var blankPlaceholder: String? { nil }
  var picksMode: Bool { true }
  var showsStartScreen: Bool { false }
  var favoritePrompts: FavoritePrompts? { nil }
  var commandBookmarks: BookmarkStore? { nil }
  func restorableSessionChanged() {}
}

/// What a conversation tells the Viewer its host made for it.
@MainActor
package protocol ConversationViewer: AnyObject {
  /// The conversation came on screen.
  func resume()
  /// The conversation left the screen.
  func suspend()
  /// The session went idle while the conversation was off screen.
  func finishDriving()
  /// Takes in the session as each refresh finds it.
  func follow(_ session: Session, isBusy: Bool)
  func close()
  /// What takes a menu command or a targetless button's action in the Viewer while the conversation is on screen.
  var responders: [AnyObject] { get }
}

/// The person declined to trust a folder, so Claude does not start there and nothing is reported.
package struct TrustDeclined: Error {
  package init() {}
}

/// The prompt's usage gauge sends this up the responder chain, which a host answers to show its plan usage.
@MainActor @objc package protocol PlanUsageActions {
  func showPlanUsage(_ sender: Any?)
}
