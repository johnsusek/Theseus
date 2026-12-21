import AppKit
import ClaudeEngine
import ClaudeWorkspace

/// What the Projects window asks of its conversations, shown as a table or as tiles.
@MainActor
protocol ConversationList: AnyObject {
  /// The rows selected: conversations and groups.
  var selectedItems: [AnyObject] { get }
  /// Every conversation listed, subagents included, in the order shown.
  var listedSessions: [Session] { get }
  /// Selects `items` and shows the first; false when none of them is listed.
  @discardableResult
  func select(_ items: [AnyObject]) -> Bool
  /// The conversation whose row or tile holds `control`.
  func session(for control: NSView) -> Session?
  /// Shows the current values of the rows or tiles on screen.
  func refreshCells()
}

extension ConversationList {
  /// The conversations selected, without the groups.
  var selectedSessions: [Session] { selectedItems.compactMap { $0 as? Session } }

  /// The session of the row or tile holding `control`, with the request its Activity cell offers to answer.
  func request(for control: NSView) -> (session: Session, request: PermissionRequest)? {
    var cell = control.superview

    while let view = cell, !(view is ActivityCellView) { cell = view.superview }

    guard let session = session(for: control), let request = (cell as? ActivityCellView)?.listedRequest else { return nil }

    return (session, request)
  }
}
