import AppKit

/// Makes a pull-down list's rows act like a menu's items: the pointer selects the row it moves over, which `select` gets to accept
/// or ignore. Its owner keeps it, since a tracking area does not.
final class PointerSelection: NSResponder {
  private weak var table: NSTableView?
  private let select: (Int) -> Void

  init(_ table: NSTableView, select: @escaping (Int) -> Void) {
    self.table = table
    self.select = select
    super.init()
    table.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PointerSelection is built in code") }

  override func mouseMoved(with event: NSEvent) {
    guard let table else { return }

    let row = table.row(at: table.convert(event.locationInWindow, from: nil))

    if row >= 0, row != table.selectedRow { select(row) }
  }
}

/// Press, drag and release, as in a pull-down menu, for a list popover that a mouse-down just opened: while the button stays down,
/// `select` gets the row under the pointer, and releasing over a row it selected runs `open`. Releasing anywhere else leaves the popover
/// open, so a plain click still works.
@MainActor
func trackMenuPress(in table: NSTableView, select: (Int) -> Void, open: () -> Void) {
  guard NSApp.currentEvent?.type == .leftMouseDown, NSEvent.pressedMouseButtons & 1 != 0 else { return }

  while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
    var row = -1

    if let window = table.window {
      let point = table.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
      row = table.visibleRect.contains(point) ? table.row(at: point) : -1
    }

    if row >= 0, row != table.selectedRow { select(row) }

    guard event.type == .leftMouseUp else { continue }

    if row >= 0, row == table.selectedRow { open() }

    return
  }
}

/// A row highlighted as a menu highlights its item: in the accent color, wherever the keyboard is.
final class MenuRowView: NSTableRowView {
  override var isEmphasized: Bool {
    get { true }
    set {}
  }
}
