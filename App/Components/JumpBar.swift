import AppKit

/// An Xcode-style jump bar: a row of `JumpBarSegment`s whose menus fill as they open. `ConversationJumpBar` and `FileJumpBar` build
/// on it.
class JumpBar: NSSplitViewItemAccessoryViewController {
  private let row = NSStackView()
  private(set) var segments: [JumpBarSegment] = []
  /// The items of the menu of the segment at an index, and the one to open over the segment.
  var fill: (_ index: Int) -> (items: [NSMenuItem], shown: NSMenuItem?) = { _ in ([], nil) }

  override init(nibName: NSNib.Name?, bundle: Bundle?) {
    super.init(nibName: nibName, bundle: bundle)
    // The standard insets add a gap above the bar, so its label sits low.
    automaticallyAppliesContentInsets = false

    // Soft, so the toolbar's fade runs on through the bar instead of stopping at its edge.
    if #available(macOS 26.1, *) { preferredScrollEdgeEffectStyle = .soft }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("JumpBar is built in code") }

  override func loadView() {
    row.spacing = 0
    row.translatesAutoresizingMaskIntoConstraints = false
    let bar = NSView()
    bar.addSubview(row)

    NSLayoutConstraint.activate([
      bar.heightAnchor.constraint(equalToConstant: 28),
      row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
      row.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -8),
      row.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
    ])
    view = bar
  }

  /// Shows one segment per item, labeled with its title and image.
  func show(_ items: [NSMenuItem]) {
    loadViewIfNeeded()

    while segments.count < items.count {
      let index = segments.count
      // Later segments give way first, so the first names stay whole.
      let segment = JumpBarSegment(compressionResistance: .defaultLow - Float(index))
      segment.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth).isActive = true
      segment.fill = { [unowned self] in
        let (items, shown) = fill(index)
        return (fitted(items), shown)
      }
      segments.append(segment)
      row.addArrangedSubview(segment)
    }

    while segments.count > items.count { segments.removeLast().removeFromSuperview() }

    for (index, item) in items.enumerated() { segments[index].show(item, isLast: index == items.count - 1) }
  }

  /// The widest a segment or a menu item's title gets.
  static let maxWidth: CGFloat = 300

  /// Cuts each title wider than `maxWidth` short with an ellipsis, keeping the whole title as its tooltip. Menus have no width limit
  /// of their own, so one long title would widen the whole menu.
  func fitted(_ items: [NSMenuItem]) -> [NSMenuItem] {
    let font = NSFont.menuFont(ofSize: 0)
    let width = { (text: String) in (text as NSString).size(withAttributes: [.font: font]).width }

    for item in items where width(item.title) > Self.maxWidth {
      item.toolTip = item.title
      var title = item.title

      while !title.isEmpty, width(title + "…") > Self.maxWidth { title.removeLast() }

      item.title = title.trimmingCharacters(in: .whitespaces) + "…"
    }

    return items
  }
}
