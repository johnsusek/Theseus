import AppKit

extension NSEvent {
  /// Return or the keypad's Enter.
  var isReturn: Bool { keyCode == 36 || keyCode == 76 }
}

/// A table that hands Return, Space, and Delete or Forward Delete, to its owner when the owner takes them.
package final class ListTableView: NSTableView {
  package var onReturn: (() -> Void)?
  package var onSpace: (() -> Void)?
  package var onDelete: (() -> Void)?
  /// A drag takes rows only from their icons and text, as in Finder's list view; anywhere else it selects rows.
  package var dragsFromContent = false

  override package func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
    guard !dragsFromContent || isOnRowContent(mouseDownPoint) else { return false }

    return super.canDragRows(with: rowIndexes, at: mouseDownPoint)
  }

  /// When a typed character last went to type-select. AppKit doesn't say when its search ends, so a Space within a second of one
  /// continues the search, as in a name with a space, rather than reaching `onSpace`.
  private var lastTyped: TimeInterval = 0

  override package func keyDown(with event: NSEvent) {
    if event.isReturn, let onReturn { return onReturn() }

    if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty, event.timestamp - lastTyped > 1, let onSpace { return onSpace() }

    let deletes = [Character(UnicodeScalar(NSDeleteCharacter)!), Character(UnicodeScalar(NSDeleteFunctionKey)!)]

    if let key = event.charactersIgnoringModifiers?.first, deletes.contains(key), let onDelete { return onDelete() }

    super.keyDown(with: event)

    // Function keys such as the arrows arrive as characters in the private-use range.
    if let scalar = event.characters?.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar), !(0xF700...0xF8FF).contains(scalar.value), event.modifierFlags.isDisjoint(with: [.command, .control]) {
      lastTyped = event.timestamp
    }
  }
}

/// An outline that hands Return to its owner when the owner takes it.
open class ReturnOutlineView: NSOutlineView {
  package var onReturn: (() -> Void)?
  /// A drag takes rows only from their icons and text, as in Finder's list view; anywhere else it selects rows.
  package var dragsFromContent = false

  override open func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
    guard !dragsFromContent || isOnRowContent(mouseDownPoint) else { return false }

    return super.canDragRows(with: rowIndexes, at: mouseDownPoint)
  }

  override open func keyDown(with event: NSEvent) {
    if event.isReturn, let onReturn { return onReturn() }

    super.keyDown(with: event)
  }
}

extension NSTableView {
  /// Whether `point` lands on a cell's icon or on its text as drawn, not the empty part of a row or of a text field wider than its text.
  func isOnRowContent(_ point: NSPoint) -> Bool {
    let row = row(at: point)
    let column = column(at: point)

    guard row >= 0, column >= 0, let cell = view(atColumn: column, row: row, makeIfNecessary: false), let container = cell.superview, let hit = cell.hitTest(container.convert(point, from: self)), hit !== cell else { return false }

    guard let field = hit as? NSTextField else { return true }

    let local = field.convert(point, from: self)
    let width = field.attributedStringValue.size().width + 4

    switch field.alignment {
    case .right: return local.x >= field.bounds.maxX - width
    case .center: return abs(local.x - field.bounds.midX) <= width / 2
    default: return local.x <= width
    }
  }
}
