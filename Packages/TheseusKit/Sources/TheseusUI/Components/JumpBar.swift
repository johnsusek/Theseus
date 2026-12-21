import AppKit

/// An Xcode-style jump bar: a row of `JumpBarSegment`s whose menus fill as they open. `ConversationJumpBar` and `FileJumpBar` build
/// on it.
open class JumpBar: AccessoryBar {
  package private(set) var segments: [JumpBarSegment] = []
  /// The items of the menu of the segment at an index, and the one to open over the segment.
  package var fill: (_ index: Int) -> (items: [NSMenuItem], shown: NSMenuItem?) = { _ in ([], nil) }

  override open func loadView() {
    super.loadView()
    row.spacing = 0
  }

  /// Shows one segment per item, labeled with its title and image.
  package func show(_ items: [NSMenuItem]) {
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
  package func fitted(_ items: [NSMenuItem]) -> [NSMenuItem] {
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
