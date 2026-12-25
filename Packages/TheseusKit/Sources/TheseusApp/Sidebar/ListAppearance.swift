import AppKit

extension NSOutlineView {
  func configureSidebar(column identifier: String, for owner: any NSOutlineViewDataSource & NSOutlineViewDelegate, label: String, resizesColumn: Bool = true) {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))

    if resizesColumn {
      column.resizingMask = .autoresizingMask
      columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    }

    addTableColumn(column)
    outlineTableColumn = column
    headerView = nil
    style = .sourceList
    // A floating group row draws over the first header's top padding, so the gap under that header looks larger than the rest.
    floatsGroupRows = false
    dataSource = owner
    delegate = owner
    setAccessibilityLabel(label)
  }

  func sidebarScrollView() -> NSScrollView {
    let scroll = NSScrollView()
    scroll.documentView = self
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    return scroll
  }
}
