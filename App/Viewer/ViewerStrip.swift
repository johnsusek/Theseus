import AppKit
import FolderKit

/// The grid along the bottom of the Viewer: every item as an icon with one line under it, in the order they first appeared, the
/// selected one marked the way Finder's gallery marks it. Selecting an item shows it. A line parts the kept items from the passing
/// ones. It is as many rows tall as the user dragged it.
final class ViewerStrip: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private static let rowsKey = "ViewerStripRows"
  private static let offKey = "ViewerThumbnailsOff"
  private static let settings = FolderIconViewSettings(iconSize: 64, iconSpacing: 25, textSize: 11)
  static let inset = 8.0
  static var rowHeight: Double { settings.itemHeight }
  static var height: Double { inset + rowHeight * Double(rows) }

  /// How many rows show, the same for every Viewer and kept across launches.
  static var rows: Int {
    get { max(1, UserDefaults.standard.integer(forKey: rowsKey)) }
    set { UserDefaults.standard.set(newValue, forKey: rowsKey) }
  }

  /// The user hid the grid, in every Viewer and across launches.
  static var isOff: Bool {
    get { UserDefaults.standard.bool(forKey: offKey) }
    set { UserDefaults.standard.set(newValue, forKey: offKey) }
  }

  var onPresent: (String) -> Void = { _ in }
  var onRemove: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private var items: [ViewerItem] = []
  private var selectedId: String?
  /// Where the line between the kept and the passing items sits in the grid, when there are both.
  private var separator: Int?
  private var version = -1
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)

    let layout = NSCollectionViewFlowLayout()

    layout.scrollDirection = .vertical
    layout.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    layout.minimumLineSpacing = 0
    layout.minimumInteritemSpacing = 0
    layout.sectionInset = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
    collection.collectionViewLayout = layout
    collection.register(ViewerIconItem.self, forItemWithIdentifier: ViewerIconItem.identifier)
    collection.register(ViewerSeparatorItem.self, forItemWithIdentifier: ViewerSeparatorItem.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .viewerItems))
    collection.onClick = { [unowned self] index in item(at: index).map { onPresent($0.id) } }
    collection.onOpen = { [unowned self] in selectedId.map(onPresent) }
    collection.menuForItem = { [unowned self] index in item(at: index).flatMap { menuForItem($0.id) } }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none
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
    let passing = items.firstIndex { $0.source == .passing }

    self.items = items
    selectedId = selected
    version = thumbnails.version
    separator = passing == 0 ? nil : passing
    collection.reloadData()
    collection.selectionIndexPaths = Set((0..<collection.numberOfItems(inSection: 0)).map { IndexPath(item: $0, section: 0) }.filter { item(at: $0)?.id == selected })

    if moved, let index = collection.selectionIndexPaths.first {
      collection.layoutSubtreeIfNeeded()
      collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    }
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

  /// The item at a place in the grid, nil for the line.
  private func item(at index: IndexPath) -> ViewerItem? {
    guard let separator, index.item >= separator else { return items[index.item] }

    return index.item == separator ? nil : items[index.item - 1]
  }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count + (separator == nil ? 0 : 1) }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    guard let item = item(at: indexPath) else { return collectionView.makeItem(withIdentifier: ViewerSeparatorItem.identifier, for: indexPath) }

    let cell = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)

    if let thumbnails, let cell = cell as? ViewerIconItem {
      cell.show(item, icon: thumbnails.icon(for: item, width: Self.settings.iconSize), settings: Self.settings)
      cell.onRemove = item.source == .user ? { [unowned self] in onRemove(item.id) } : nil
    }

    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
    NSSize(width: indexPath.item == separator ? ViewerSeparatorItem.width : Self.settings.itemWidth, height: Self.settings.itemHeight)
  }

  /// A click on the line selects nothing, and an arrow key steps over it to the item on its other side.
  func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
    guard let separator, let index = indexPaths.first, index.item == separator else { return indexPaths }

    if NSApp.currentEvent?.type != .keyDown { return [] }

    let from = collectionView.selectionIndexPaths.first?.item ?? separator

    return [IndexPath(item: from < separator ? separator + 1 : separator - 1, section: 0)]
  }

  /// The arrow keys move the selection, and what is selected shows.
  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    if let item = indexPaths.first.flatMap(item(at:)) { onPresent(item.id) }
  }
}
