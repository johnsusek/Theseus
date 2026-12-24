import AppKit
import TheseusUI

/// A sidebar section's header row. One object per title, so the outline view sees the same item across reloads.
final class SidebarHeader {
  let title: String

  init(_ title: String) { self.title = title }
}

/// A section header of a sidebar list; the source list styles its label.
final class SidebarHeaderCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarHeaderCell")
  /// Every list's header row height.
  static let height = 26.0

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    let label = cellLabel()
    textField = label
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarHeaderCell is built in code") }
}

extension NSTableView {
  /// A header cell showing `title`, reused when the table has one.
  func headerCell(_ title: String) -> SidebarHeaderCell {
    let cell = makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
    cell.textField?.stringValue = title
    return cell
  }
}
