import AppKit

/// Press, drag and release, as in a pull-down menu, for a list popover that a mouse-down just opened: while the button stays down,
/// `select` gets the row under the pointer, and releasing over a row it selected runs `open`. Releasing anywhere else runs `close` when
/// the press was held past the double-click interval, as a held menu closes, and leaves the popover open after a quick click.
@MainActor
func trackMenuPress(in table: NSTableView, select: (Int) -> Void, open: () -> Void, close: () -> Void) {
  guard let press = NSApp.currentEvent, press.type == .leftMouseDown, NSEvent.pressedMouseButtons & 1 != 0 else { return }

  while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
    var row = -1

    if let window = table.window {
      let point = table.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
      row = table.visibleRect.contains(point) ? table.row(at: point) : -1
    }

    if row >= 0, row != table.selectedRow { select(row) }

    guard event.type == .leftMouseUp else { continue }

    if row >= 0, row == table.selectedRow { return open() }

    if event.timestamp - press.timestamp > NSEvent.doubleClickInterval { close() }

    return
  }
}
