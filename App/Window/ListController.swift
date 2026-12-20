import AppKit

/// A table whose Return key opens the selection.
final class ListTableView: NSTableView {
  var onReturn: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    // Return and Enter.
    if event.keyCode == 36 || event.keyCode == 76 { return onReturn() }

    super.keyDown(with: event)
  }
}
