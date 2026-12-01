import AppKit

/// The strip along the bottom of the Gallery: every item as a thumbnail with one line under it, in the order they first appeared,
/// the selected one marked the way Finder's gallery marks it. Selecting an item shows it.
final class ViewerStrip: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
  /// Room for a row of cells, and for the scroller when scrollers always show.
  static var height: Double { StripCell.size.height + 8 + (NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0) }

  var onPresent: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private var items: [ViewerItem] = []
  private var selectedId: String?
  private var version = -1
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)

    let layout = NSCollectionViewFlowLayout()

    layout.scrollDirection = .horizontal
    layout.itemSize = StripCell.size
    layout.minimumLineSpacing = 2
    layout.sectionInset = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
    collection.collectionViewLayout = layout
    collection.register(StripCell.self, forItemWithIdentifier: StripCell.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .viewerItems))
    collection.onClick = { [unowned self] index in onPresent(items[index.item].id) }
    collection.onOpen = { [unowned self] in selectedId.map(onPresent) }
    collection.menuForItem = { [unowned self] index in menuForItem(items[index.item].id) }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.verticalScrollElasticity = .none
    scroll.frame = bounds
    scroll.autoresizingMask = [.width, .height]
    addSubview(scroll)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerStrip is built in code") }

  func show(_ items: [ViewerItem], selected: String?, thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items || selected != selectedId || thumbnails.version != version else { return }

    let moved = selected != selectedId || items.count != self.items.count

    self.items = items
    selectedId = selected
    version = thumbnails.version
    collection.reloadData()
    collection.selectionIndexPaths = Set(items.firstIndex { $0.id == selected }.map { [IndexPath(item: $0, section: 0)] } ?? [])

    if moved, let index = collection.selectionIndexPaths.first {
      collection.layoutSubtreeIfNeeded()
      collection.scrollToItems(at: [index], scrollPosition: .nearestVerticalEdge)
    }
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let cell = collectionView.makeItem(withIdentifier: StripCell.identifier, for: indexPath)
    let item = items[indexPath.item]

    (cell as? StripCell)?.show(item, image: thumbnails?.image(for: item))
    return cell
  }

  /// The arrow keys move the selection, and what is selected shows.
  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    if let index = indexPaths.first { onPresent(items[index.item].id) }
  }
}

/// A thumbnail over its label. Selected, the thumbnail sits on a gray tile and the label on the selection color.
final class StripCell: ViewerCell {
  static let identifier = NSUserInterfaceItemIdentifier("StripCell")
  static let size = NSSize(width: 96, height: 88)
  private static let pictureFrame = NSRect(x: 12, y: 8, width: 72, height: 54)
  private let label = NSTextField(labelWithString: "")

  override func loadView() {
    let root = ViewerCellView(frame: NSRect(origin: .zero, size: Self.size))

    label.font = .systemFont(ofSize: 11)
    label.alignment = .center
    label.frame = NSRect(x: 4, y: 68, width: Self.size.width - 8, height: 14)
    picture.frame = Self.pictureFrame
    root.addSubview(picture)
    root.addSubview(label)
    root.onDraw = { [unowned self] bounds in draw(in: bounds) }
    view = root
  }

  override func show(_ item: ViewerItem, image: NSImage?) {
    super.show(item, image: image)
    label.stringValue = item.label
    label.lineBreakMode = item.kind == .file ? .byTruncatingMiddle : .byTruncatingTail
    view.needsDisplay = true
  }

  private func draw(in bounds: NSRect) {
    let color: NSColor = isSelected && isEmphasized ? .alternateSelectedControlTextColor : .labelColor

    if label.textColor != color { label.textColor = color }

    if isSelected {
      NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
      NSBezierPath(roundedRect: Self.pictureFrame.insetBy(dx: -5, dy: -5), xRadius: 6, yRadius: 6).fill()
      // The label's tile hugs its text, up to the cell's width.
      let width = min(ceil(label.intrinsicContentSize.width) + 8, bounds.width - 2)

      (isEmphasized ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor).setFill()
      NSBezierPath(roundedRect: NSRect(x: (bounds.width - width) / 2, y: label.frame.minY - 1, width: width, height: label.frame.height + 2), xRadius: 4, yRadius: 4).fill()
    }

    drawMenuRing(in: bounds, radius: 7)
  }
}
