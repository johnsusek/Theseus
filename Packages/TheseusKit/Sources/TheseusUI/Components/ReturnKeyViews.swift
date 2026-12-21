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

  override open func keyDown(with event: NSEvent) {
    if event.isReturn, let onReturn { return onReturn() }

    super.keyDown(with: event)
  }
}
