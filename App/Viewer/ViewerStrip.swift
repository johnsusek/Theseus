import AppKit
import FolderKit

/// The strip along the bottom of the Gallery: every item as an icon with one line under it, in the order they first appeared, the
/// selected one marked the way Finder's gallery marks it. Selecting an item shows it.
final class ViewerStrip: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
  /// Room for a row of cells, and for the scroller when scrollers always show.
  static var height: Double { settings.itemHeight + 8 + (NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0) }
  private static let settings = FolderIconViewSettings(iconSize: 64, iconSpacing: 0, textSize: 11)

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
    layout.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    layout.minimumLineSpacing = 0
    layout.sectionInset = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
    collection.collectionViewLayout = layout
    collection.register(ViewerIconItem.self, forItemWithIdentifier: ViewerIconItem.identifier)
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
    let cell = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)
    let item = items[indexPath.item]

    if let thumbnails { (cell as? ViewerIconItem)?.show(item, icon: thumbnails.icon(for: item, width: Self.settings.iconSize), settings: Self.settings) }

    return cell
  }

  /// The arrow keys move the selection, and what is selected shows.
  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    if let index = indexPaths.first { onPresent(items[index.item].id) }
  }
}
