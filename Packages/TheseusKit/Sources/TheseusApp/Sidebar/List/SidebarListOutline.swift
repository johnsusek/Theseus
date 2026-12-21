import AppKit
import TheseusUI

/// A sidebar list's outline: hands Return, and a click on the row already selected, to its list when the list takes them.
final class SidebarListOutline: ReturnOutlineView {
  var onClickSelected: (() -> Void)?

  override func mouseDown(with event: NSEvent) {
    let clicked = row(at: convert(event.locationInWindow, from: nil))
    let wasSelected = clicked >= 0 && clicked == selectedRow
    super.mouseDown(with: event)

    if wasSelected, clicked == selectedRow, event.clickCount == 1 { onClickSelected?() }
  }
}
