import AppKit

/// Makes a list's rows act like a menu's items: the pointer selects the row it moves over, which `select` gets to accept or ignore.
/// Its owner keeps it, since a tracking area does not.
package final class PointerSelection: NSResponder {
  private weak var table: NSTableView?
  private let select: (Int) -> Void

  package init(_ table: NSTableView, select: @escaping (Int) -> Void) {
    self.table = table
    self.select = select
    super.init()
    table.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PointerSelection is built in code") }

  override package func mouseMoved(with event: NSEvent) {
    guard let table else { return }

    let row = table.row(at: table.convert(event.locationInWindow, from: nil))

    if row >= 0, row != table.selectedRow { select(row) }
  }
}

/// A row highlighted as a menu highlights its item: in the accent color, wherever the keyboard is.
package final class MenuRowView: NSTableRowView {
  override package var isEmphasized: Bool {
    get { true }
    set {}
  }
}
