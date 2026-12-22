import AppKit
import TheseusUI

/// A sidebar list's row: a leading mark or image, the title with an optional subtitle under it, an optional view at the row's end, and
/// the bookmark badge after everything. Hidden parts take no room.
final class SidebarRowCell: NSTableCellView {
  /// The leading status mark, hidden while it shows none.
  let mark = MarkView()
  /// The leading image, hidden while it has none.
  let icon = NSImageView()
  let title = NSTextField(labelWithString: "")
  /// Secondary text on a second line; hidden while empty.
  let subtitle = NSTextField(labelWithString: "")
  /// The view at the row's end, fixed when the cell is made.
  let trailing: NSView?
  let bookmark = BookmarkBadge()
  private var shownTitle = ""
  private lazy var iconWidthConstraint = icon.widthAnchor.constraint(equalToConstant: 0)

  /// The one row-height rule: a row of `lines` lines in `table`, one or two.
  static func height(lines: Int, in table: NSTableView) -> CGFloat { table.rowHeight + (lines > 1 ? 12 : 0) }

  /// While true the title is editable, and `show(title:subtitle:)` leaves it alone; ending puts back the title last shown.
  var isRenaming = false {
    didSet {
      guard isRenaming != oldValue else { return }

      title.isEditable = isRenaming
      title.cell?.isScrollable = isRenaming

      if !isRenaming { title.stringValue = shownTitle }
    }
  }

  /// A column the leading image is centered in, so names line up whatever the image's width; nil fits the image.
  var iconWidth: CGFloat? {
    didSet {
      iconWidthConstraint.constant = iconWidth ?? 0
      iconWidthConstraint.isActive = iconWidth != nil
    }
  }

  /// `followsRowSize` hands the title and image to the table, which sizes their font and symbols by the sidebar's row size.
  /// `showsBookmark` keeps room at the row's end for the bookmark badge, in the box every sidebar puts it in.
  init(_ identifier: NSUserInterfaceItemIdentifier, trailing: NSView? = nil, followsRowSize: Bool = false, showsBookmark: Bool = false) {
    self.trailing = trailing
    super.init(frame: .zero)
    self.identifier = identifier
    icon.isHidden = true
    icon.setContentHuggingPriority(.required, for: .horizontal)
    subtitle.textColor = .secondaryLabelColor
    subtitle.isHidden = true

    if followsRowSize {
      textField = title
      imageView = icon
    }

    for label in [title, subtitle] {
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      label.cell?.usesSingleLineMode = true
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    let text = NSStackView(views: [title, subtitle])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 1
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    let row = NSStackView(views: [mark, icon, text, spacer] + [trailing].compactMap { $0 })
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    trailing?.setContentHuggingPriority(.required, for: .horizontal)
    trailing?.setContentCompressionResistancePriority(.required, for: .horizontal)
    addSubview(row)
    // The row reaches the edge unless the badge's box holds it back.
    let reach = row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
    reach.priority = showsBookmark ? .defaultHigh : .required
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      reach,
      row.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])

    if showsBookmark { bookmark.place(in: self, after: row, before: trailingAnchor, inset: 6) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarRowCell is built in code") }

  /// Shows `text` as the title, except while it is being renamed, and `detail` under it; an empty `detail` hides the second line.
  func show(title text: String, subtitle detail: String = "") {
    shownTitle = text
    subtitle.stringValue = detail
    subtitle.isHidden = detail.isEmpty

    guard !isRenaming else { return }

    title.stringValue = text
  }

  /// Leads with `shown`, in place of an image.
  func show(mark shown: Mark?) {
    icon.isHidden = true
    mark.show(shown)
  }

  /// Leads with `image` in `tint`, or the image's own colors, in place of a mark; nil leads with nothing.
  func show(icon image: NSImage?, tint: NSColor? = nil) {
    mark.show(nil)
    icon.image = image
    icon.contentTintColor = tint
    icon.isHidden = image == nil
  }
}

extension NSTableView {
  /// A row cell reused from the table, or a new one with the view `trailing` makes. A cell keeps its trailing view, how it follows the
  /// row size and whether it shows bookmarks, so rows that differ in any of them take their own `identifier`.
  func rowCell(_ identifier: NSUserInterfaceItemIdentifier, followsRowSize: Bool = false, showsBookmark: Bool = false, trailing: () -> NSView? = { nil }) -> SidebarRowCell {
    if let cell = makeView(withIdentifier: identifier, owner: nil) as? SidebarRowCell { return cell }

    return SidebarRowCell(identifier, trailing: trailing(), followsRowSize: followsRowSize, showsBookmark: showsBookmark)
  }

  /// A row of a window's section list, reusing `shown`: a symbol, a title, and a count at the trailing end that zero hides, as in Mail.
  func countCell(_ identifier: NSUserInterfaceItemIdentifier, shown: NSView?, title: String, symbol: String, count: Int, tip: String? = nil) -> SidebarRowCell {
    let cell = shown as? SidebarRowCell ?? rowCell(identifier, followsRowSize: true) {
      let label = NSTextField(labelWithString: "")
      label.textColor = .secondaryLabelColor
      return label
    }
    cell.toolTip = tip
    cell.iconWidth = 22
    cell.show(title: title)
    cell.show(icon: NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
    (cell.trailing as? NSTextField)?.stringValue = count.formatted()
    cell.trailing?.isHidden = count == 0
    return cell
  }
}
