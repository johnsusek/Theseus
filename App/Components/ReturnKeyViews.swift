import AppKit

extension NSEvent {
  /// Return or the keypad's Enter.
  var isReturn: Bool { keyCode == 36 || keyCode == 76 }
}

/// A table that hands Return, Space, and Delete or Forward Delete, to its owner when the owner takes them.
final class ListTableView: NSTableView {
  var onReturn: (() -> Void)?
  var onSpace: (() -> Void)?
  var onDelete: (() -> Void)?

  override func keyDown(with event: NSEvent) {
    if event.isReturn, let onReturn { return onReturn() }

    if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty, let onSpace { return onSpace() }

    let deletes = [Character(UnicodeScalar(NSDeleteCharacter)!), Character(UnicodeScalar(NSDeleteFunctionKey)!)]

    if let key = event.charactersIgnoringModifiers?.first, deletes.contains(key), let onDelete { return onDelete() }

    super.keyDown(with: event)
  }
}

/// An outline that hands Return to its owner when the owner takes it.
class ReturnOutlineView: NSOutlineView {
  var onReturn: (() -> Void)?

  override func keyDown(with event: NSEvent) {
    if event.isReturn, let onReturn { return onReturn() }

    super.keyDown(with: event)
  }
}
