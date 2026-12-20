import AppKit

/// An Xcode-style jump bar: a row of pop-up buttons with a chevron between each pair. Each menu fills as it opens and opens with
/// the item on screen over its button. `ConversationJumpBar` and `FileJumpBar` build on it.
class JumpBar: NSSplitViewItemAccessoryViewController {
  private let row = NSStackView()
  private(set) var segments: [NSPopUpButton] = []
  private var chevrons: [NSImageView] = []
  /// The items of the menu of the segment at an index, and the one to open over the button.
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
    rebuild(count: items.count)

    for (segment, item) in zip(segments, items) {
      item.image = item.image.map { titledIcon($0, side: 14) }
      (segment.cell as? NSPopUpButtonCell)?.menuItem = item
    }

  }

  private func rebuild(count: Int) {
    guard segments.count != count else { return }

    while segments.count < count {
      let segment = TightPopUpButton(frame: .zero, pullsDown: false)
      segment.bezelStyle = .automatic
      segment.controlSize = .small
      segment.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
      segment.showsBorderOnlyWhileMouseInside = true
      segment.borderShape = .roundedRectangle
      segment.prefersCompactControlSizeMetrics = true
      segment.usesItemFromMenu = false
      segment.altersStateOfSelectedItem = false
      // Later segments give way first, so the first names stay whole.
      segment.setContentCompressionResistancePriority(.defaultLow - Float(segments.count), for: .horizontal)
      segment.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth).isActive = true
      NotificationCenter.default.addObserver(self, selector: #selector(willPopUp(_:)), name: NSPopUpButton.willPopUpNotification, object: segment)
      NotificationCenter.default.addObserver(self, selector: #selector(menuClosed(_:)), name: NSMenu.didEndTrackingNotification, object: segment.menu)
      // The bar may not lay out again when only a segment's width changes, as when it was hidden while its labels changed.
      segment.postsFrameChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(segmentResized), name: NSView.frameDidChangeNotification, object: segment)
      segment.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: ["index": segments.count]))
      segments.append(segment)
      let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: nil) ?? NSImage())
      chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize(for: .small), weight: .regular)
      chevron.contentTintColor = .secondaryLabelColor
      chevrons.append(chevron)
    }

    segments.removeLast(segments.count - count)
    chevrons.removeLast(chevrons.count - count)
    var views: [NSView] = []

    for (index, segment) in segments.enumerated() {
      if index > 0 { views.append(chevrons[index - 1]) }

      views.append(segment)
    }

    row.setViews(views, in: .leading)

    // Each chevron tucks under the pop-up arrows of the segment before it, so that segment's hover bezel covers it.
    for index in segments.indices.dropLast() { row.addSubview(chevrons[index], positioned: .below, relativeTo: segments[index]) }
  }

  /// Pulls each chevron left into the arrow space of the segment before it, so the gap from that name to the chevron matches the
  /// gap from the chevron to the next name.
  override func viewDidLayout() {
    super.viewDidLayout()
    spaceChevrons()
  }

  @objc private func segmentResized() { spaceChevrons() }

  private func spaceChevrons() {
    let scale = view.window?.backingScaleFactor ?? 2

    for index in segments.indices.dropLast() {
      let before = segments[index], after = segments[index + 1], chevron = chevrons[index]
      guard before.bounds.width > 0, after.bounds.width > 0, let beforeCell = before.cell as? NSPopUpButtonCell, let afterCell = after.cell as? NSPopUpButtonCell, let font = before.font else { continue }

      // Glyph ink, not advance widths, so the side bearings of the last and first letters don't skew the gaps.
      let ink = { (title: String?) in (title ?? "").boundingRect(with: .zero, options: [.usesLineFragmentOrigin, .usesDeviceMetrics], attributes: [.font: font]) }
      let textEnd = beforeCell.titleRect(forBounds: before.bounds).minX + ink(beforeCell.menuItem?.title).maxX
      // The next segment starts at its icon when it has one, else at its name.
      let start = afterCell.menuItem?.image == nil ? afterCell.titleRect(forBounds: after.bounds).minX + ink(afterCell.menuItem?.title).minX : afterCell.imageRect(forBounds: after.bounds).minX
      // The stack spaces alignment rects, and the hover bezel fills the alignment rect. From the name before to its bezel edge,
      // and from the next segment's alignment edge to its start:
      let arrows = before.bounds.width - before.alignmentRectInsets.right - textEnd
      let lead = start - after.alignmentRectInsets.left
      // Both gaps around the chevron stay equal and wide enough that the bezel ends 3 points before the next segment's start.
      let gap = (max(lead, (3 + arrows - chevron.bounds.width) / 2) * scale).rounded(.up) / scale

      if row.customSpacing(after: before) != gap - arrows { row.setCustomSpacing(gap - arrows, after: before) }

      if row.customSpacing(after: chevron) != gap - lead { row.setCustomSpacing(gap - lead, after: chevron) }
    }
  }

  /// The hover bezel is translucent, so the chevron under a segment hides while the pointer is over it or its menu is open.
  override func mouseEntered(with event: NSEvent) {
    guard let index = event.trackingArea?.userInfo?["index"] as? Int, index < chevrons.count else { return }

    chevrons[index].alphaValue = 0
  }

  override func mouseExited(with event: NSEvent) {
    guard let index = event.trackingArea?.userInfo?["index"] as? Int, index < chevrons.count, index != openIndex else { return }

    chevrons[index].alphaValue = 1
  }

  private var openIndex: Int?

  @objc private func menuClosed(_ notification: Notification) {
    guard let index = segments.firstIndex(where: { $0.menu === notification.object as? NSMenu }) else { return }

    openIndex = nil

    guard index < chevrons.count else { return }

    let segment = segments[index]
    let pointer = segment.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
    chevrons[index].alphaValue = segment.bounds.contains(pointer) ? 0 : 1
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

  @objc private func willPopUp(_ notification: Notification) {
    guard let segment = notification.object as? NSPopUpButton, let index = segments.firstIndex(of: segment), let menu = segment.menu else { return }

    openIndex = index

    if index < chevrons.count { chevrons[index].alphaValue = 0 }

    let (items, shown) = fill(index)
    menu.items = fitted(items)

    if let shown { segment.select(shown) }
  }
}

/// A pop-up button 4 points narrower than its natural size, which pulls its arrows closer to the label; any more truncates the label.
final class TightPopUpButton: NSPopUpButton {
  override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width - 4, height: super.intrinsicContentSize.height) }
}
