import AppKit

extension NSEvent {
  /// Return or the keypad's Enter.
  var isReturn: Bool { keyCode == 36 || keyCode == 76 }
}

/// A table whose Return key opens the selection.
final class ListTableView: NSTableView {
  var onReturn: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    if event.isReturn { return onReturn() }

    super.keyDown(with: event)
  }
}

/// An outline that hands Return to its owner.
class ReturnOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    if event.isReturn { return onReturn() }

    super.keyDown(with: event)
  }
}
