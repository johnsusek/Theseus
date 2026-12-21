import AppKit

/// A label for a table cell: one line, truncated, in the system font.
@MainActor
func cellLabel(_ color: NSColor = .labelColor) -> NSTextField {
  let label = NSTextField(labelWithString: "")
  label.textColor = color
  label.lineBreakMode = .byTruncatingTail
  label.translatesAutoresizingMaskIntoConstraints = false
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}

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
