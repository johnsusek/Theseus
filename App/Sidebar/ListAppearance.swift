import AppKit
import TheseusCore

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

/// The point size of status dot symbols.
let statusDotSize = 7.0

/// How a status mark looks wherever it is drawn, in the sidebar's dot colors: orange while waiting, a red cross after a failure, gray
/// while running, blue while unread.
extension StatusMark {
  var symbol: String { self == .failed ? "xmark.circle.fill" : "circle.fill" }
  var color: NSColor {
    switch self {
    case .waiting: .systemOrange
    case .failed: .systemRed
    case .running: .systemGray
    case .unread: .systemBlue
    }
  }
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
