import AppKit

/// The Viewer's items as a grid of cards that fills the panel: a picture over a title and a site or folder. A click on a card
/// shows it in Gallery; the arrow keys only move the selection.
final class ViewerGrid: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  var onPresent: (String) -> Void = { _ in }
  var onSelect: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private let flow = NSCollectionViewFlowLayout()
  private var items: [ViewerItem] = []
  private var selectedId: String?
  private var version = -1
  private var laidOutWidth = 0.0
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)
    flow.minimumLineSpacing = 12
    flow.minimumInteritemSpacing = 12
    flow.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    collection.collectionViewLayout = flow
    collection.register(CardCell.self, forItemWithIdentifier: CardCell.identifier)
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
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.frame = bounds
    scroll.autoresizingMask = [.width, .height]
    addSubview(scroll)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerGrid is built in code") }

  /// The cards share the width in as many columns as fit at 160 pt or more.
  override func layout() {
    super.layout()
    guard bounds.width != laidOutWidth else { return }

    laidOutWidth = bounds.width
    flow.invalidateLayout()
  }

  func show(_ items: [ViewerItem], selected: String?, thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items || selected != selectedId || thumbnails.version != version else { return }

    self.items = items
    selectedId = selected
    version = thumbnails.version
    collection.reloadData()
    collection.selectionIndexPaths = Set(items.firstIndex { $0.id == selected }.map { [IndexPath(item: $0, section: 0)] } ?? [])
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let cell = collectionView.makeItem(withIdentifier: CardCell.identifier, for: indexPath)
    let item = items[indexPath.item]

    (cell as? CardCell)?.show(item, image: thumbnails?.image(for: item))
    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
    let room = max(160, scroll.contentSize.width - flow.sectionInset.left - flow.sectionInset.right)
    let columns = max(1, floor((room + flow.minimumInteritemSpacing) / (160 + flow.minimumInteritemSpacing)))
    let width = floor((room - (columns - 1) * flow.minimumInteritemSpacing) / columns)

    return NSSize(width: width, height: floor(width * CardCell.pictureShape) + CardCell.footer)
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    guard let index = indexPaths.first else { return }

    selectedId = items[index.item].id
    onSelect(items[index.item].id)
  }
}

/// A card: the item's picture over its title and its site or folder, in the outline the transcript's page card has.
final class CardCell: ViewerCell {
  static let identifier = NSUserInterfaceItemIdentifier("CardCell")
  static let pictureShape = 0.62
  static let footer = 50.0
  private let name = NSTextField(labelWithString: "")
  private let place = NSTextField(labelWithString: "")

  override func loadView() {
    let root = ViewerCellView()

    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.lineBreakMode = .byTruncatingTail
    place.font = .systemFont(ofSize: 11)
    place.textColor = .secondaryLabelColor
    place.lineBreakMode = .byTruncatingMiddle
    picture.cornerRadius = 0

    for view in [picture, name, place] as [NSView] { root.addSubview(view) }

    root.onDraw = { [unowned self] bounds in draw(in: bounds) }
    root.onLayout = { [unowned self] bounds in
      let top = bounds.height - Self.footer

      picture.frame = NSRect(x: 1, y: 1, width: bounds.width - 2, height: top - 1)
      name.frame = NSRect(x: 12, y: top + 8, width: bounds.width - 24, height: 17)
      place.frame = NSRect(x: 12, y: top + 26, width: bounds.width - 24, height: 14)
    }
    view = root
  }

  override func show(_ item: ViewerItem, image: NSImage?) {
    super.show(item, image: image)
    name.stringValue = item.label
    place.stringValue = item.place
    view.needsDisplay = true
  }

  private func draw(in bounds: NSRect) {
    let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
    let top = bounds.height - Self.footer

    NSColor.controlBackgroundColor.setFill()
    outline.fill()
    NSColor.separatorColor.setStroke()
    outline.stroke()
    NSBezierPath.strokeLine(from: NSPoint(x: 0.5, y: top + 0.5), to: NSPoint(x: bounds.width - 0.5, y: top + 0.5))

    if isSelected {
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)

      ring.lineWidth = 2
      (isEmphasized ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor).setStroke()
      ring.stroke()
    }

    drawMenuRing(in: bounds.insetBy(dx: -3, dy: -3), radius: 12)
  }
}
