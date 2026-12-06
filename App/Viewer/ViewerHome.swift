import AppKit
import FolderKit

/// The start page: what the transcript showed and what the user opened, as icons with one line under them in a section each. A click
/// or Return on an item opens it.
final class ViewerHome: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  static let settings = FolderIconViewSettings(iconSize: 64, iconSpacing: 25, textSize: 11)
  private static let inset = 12.0

  var onChoose: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private let placeholder = ViewerPlaceholder()
  private var items: [ViewerItem] = []
  private var sections: [(title: String, items: [ViewerItem])] = []
  private var version = -1
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)

    let layout = NSCollectionViewFlowLayout()

    layout.scrollDirection = .vertical
    layout.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    layout.minimumLineSpacing = 0
    layout.minimumInteritemSpacing = 0
    collection.collectionViewLayout = layout
    collection.register(ViewerIconItem.self, forItemWithIdentifier: ViewerIconItem.identifier)
    collection.register(ViewerSectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ViewerSectionHeader.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .viewerHome))
    collection.onClick = { [unowned self] index in onChoose(item(at: index).id) }
    collection.onOpen = { [unowned self] _ in collection.selectionIndexPaths.first.map { onChoose(item(at: $0).id) } }
    collection.menuForItem = { [unowned self] index in menuForItem(item(at: index).id) }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none

    placeholder.show(symbol: "square.grid.2x2", title: String(localized: .viewerEmpty))

    for view in [scroll, placeholder] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerHome is built in code") }

  func show(_ items: [ViewerItem], thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items || thumbnails.version != version else { return }

    self.items = items
    version = thumbnails.version
    sections = [(String(localized: .viewerHomeFromClaude), items.filter(\.isFromClaude)), (String(localized: .viewerHomeOpened), items.filter { !$0.isFromClaude })].filter { !$0.items.isEmpty }
    collection.reloadData()
    placeholder.isHidden = !items.isEmpty
  }

  private func item(at index: IndexPath) -> ViewerItem { sections[index.section].items[index.item] }

  /// The item's icon cell, scrolled into view, while the start page shows.
  func cell(for id: String) -> ViewerIconItem? {
    guard !isHiddenOrHasHiddenAncestor, let index = sections.indices.lazy.compactMap({ section in self.sections[section].items.firstIndex { $0.id == id }.map { IndexPath(item: $0, section: section) } }).first else { return nil }

    collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    collection.layoutSubtreeIfNeeded()
    return collection.item(at: index) as? ViewerIconItem
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = item(at: indexPath)
    let cell = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)

    if let thumbnails, let cell = cell as? ViewerIconItem { cell.show(item, icon: thumbnails.icon(for: item, width: Self.settings.iconSize), settings: Self.settings) }

    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ViewerSectionHeader.identifier, for: indexPath)

    (header as? ViewerSectionHeader)?.title.stringValue = sections[indexPath.section].title
    return header
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    NSSize(width: collectionView.bounds.width, height: ViewerSectionHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
  }
}
