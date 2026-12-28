import AppKit

/// The menu commands the app answers when no window takes them, which the app delegate implements. Menus and controls name these
/// selectors and leave the target to the responder chain.
@MainActor @objc
public protocol AppActions {
  func showSettings(_ sender: Any?)
  func showProjects(_ sender: Any?)
  func newConversation(_ sender: Any?)
  func showQuickConversation(_ sender: Any?)
  func newProject(_ sender: Any?)
  func openProject(_ sender: Any?)
  func showProject(_ sender: NSMenuItem)
  func closeTabOrWindow(_ sender: Any?)
  func editBookmarks(_ sender: Any?)
  func togglePromptSuggestions(_ sender: Any?)
  func toggleSidebarDetached(_ sender: Any?)
  func toggleViewerDetached(_ sender: Any?)
  func togglePauseAllTriggers(_ sender: Any?)
  func answerRow(_ sender: NSControl)
  func increaseTranscriptFontSize(_ sender: Any?)
  func decreaseTranscriptFontSize(_ sender: Any?)
  func resetTranscriptFontSize(_ sender: Any?)
  func increaseImageSize(_ sender: Any?)
  func decreaseImageSize(_ sender: Any?)
  func resetImageSize(_ sender: Any?)
}
