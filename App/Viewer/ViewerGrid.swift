import AppKit
import FolderKit

/// The Viewer's items as a grid that fills the panel, drawn like Finder's icon view at the size the footer's slider sets. A click on an
/// item shows it in Gallery; the arrow keys only move the selection.
final class ViewerGrid: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
  static let iconSizes: ClosedRange<Double> = 64...256
  private static let iconSizeKey = "ViewerIconSize"

  /// The width of every Viewer's thumbnails in Grid, remembered.
  static var iconSize: Double {
    get { UserDefaults.standard.object(forKey: iconSizeKey) as? Double ?? 128 }
    set { UserDefaults.standard.set(newValue, forKey: iconSizeKey) }
  }

  var onPresent: (String) -> Void = { _ in }
  var onSelect: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private let flow = NSCollectionViewFlowLayout()
  private var settings = FolderIconViewSettings(iconSize: ViewerGrid.iconSize)
  private var items: [ViewerItem] = []
  private var selectedId: String?
  private var version = -1
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)
    flow.minimumLineSpacing = 0
    flow.minimumInteritemSpacing = 0
    flow.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    flow.itemSize = NSSize(width: settings.itemWidth, height: settings.itemHeight)
    collection.collectionViewLayout = flow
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
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.frame = bounds
    scroll.autoresizingMask = [.width, .height]
    addSubview(scroll)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerGrid is built in code") }

  func show(_ items: [ViewerItem], selected: String?, thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items || selected != selectedId || thumbnails.version != version || settings.iconSize != Self.iconSize else { return }

    self.items = items
    selectedId = selected
    version = thumbnails.version

    if settings.iconSize != Self.iconSize {
      settings = FolderIconViewSettings(iconSize: Self.iconSize)
      flow.itemSize = NSSize(width: settings.itemWidth, height: settings.itemHeight)
    }

    collection.reloadData()
    collection.selectionIndexPaths = Set(items.firstIndex { $0.id == selected }.map { [IndexPath(item: $0, section: 0)] } ?? [])
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let cell = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)
    let item = items[indexPath.item]

    if let thumbnails { (cell as? ViewerIconItem)?.show(item, icon: thumbnails.icon(for: item, width: settings.iconSize), settings: settings) }

    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    guard let index = indexPaths.first else { return }

    selectedId = items[index.item].id
    onSelect(items[index.item].id)
  }
}
