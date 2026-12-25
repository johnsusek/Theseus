import AppKit
import FolderKit
import UniformTypeIdentifiers

/// One thing a list's icon view shows.
struct GridItem {
  let id: AnyHashable
  let name: String
  let icon: NSImage
  /// The file a drag carries out of the window, nil for a thing that is no file.
  let file: URL?
  var toolTip: String?
}

@MainActor
extension GridItem {
  /// The file's icon as Finder shows it, or the symbol for a thing that is no file. Each is read once, since the lists show their
  /// rows again every few seconds.
  static func icon(file: URL?, symbol: String) -> NSImage {
    let key = file?.path ?? "symbol:\(symbol)"

    if let cached = icons[key] { return cached }

    var image = file.map { NSWorkspace.shared.icon(forFile: $0.path) }

    if image == nil, let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
      image = symbolImage.withSymbolConfiguration(.init(pointSize: RowGrid.settings.iconSize * 0.6, weight: .regular)) ?? symbolImage
    }

    let made = image ?? NSImage()
    icons[key] = made
    return made
  }

  private static var icons: [String: NSImage] = [:]

  /// The plain document icon, which every conversation shows.
  static let documentIcon = NSWorkspace.shared.icon(for: .data)
}

/// A list's icon view: FolderKit cells in titled sections, which select as Finder's icon view does. A double click or Return opens,
/// a right click offers the menu for the selection when it holds the item clicked and for that item alone otherwise, and a drag
/// copies the items' files out.
@MainActor
final class RowGrid: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  static let settings = FolderIconViewSettings(iconSize: 48, iconSpacing: 25, textSize: 11)
  let scroll = NSScrollView()
  let collection = IconCollectionView()
  private let flow = NSCollectionViewFlowLayout()
  private var sections: [(title: String?, items: [GridItem])] = []
  /// The user changed the selection.
  var onSelect: () -> Void = {}
  /// A double click on an item, or Return on the selection.
  var onOpen: ([AnyHashable]) -> Void = { _ in }
  /// The context menu's items for the things it acts on.
  var menuItems: ([AnyHashable]) -> [NSMenuItem] = { _ in [] }

  /// The ids of the selected items, in the order they show.
  var selectedIds: [AnyHashable] { collection.selectionIndexPaths.sorted().map { item(at: $0).id } }

  init(label: String) {
    super.init()
    flow.scrollDirection = .vertical
    flow.minimumLineSpacing = 0
    flow.minimumInteritemSpacing = 0
    flow.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    collection.collectionViewLayout = flow
    collection.register(IconGridItem.self, forItemWithIdentifier: IconGridItem.identifier)
    collection.register(IconGridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: IconGridHeader.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.allowsMultipleSelection = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(label)
    collection.setDraggingSourceOperationMask(.copy, forLocal: false)
    collection.setDraggingSourceOperationMask(.copy, forLocal: true)
    collection.onDoubleClick = { [unowned self] index in onOpen([item(at: index).id]) }
    collection.onOpen = { [unowned self] in
      let ids = selectedIds

      if !ids.isEmpty { onOpen(ids) }
    }
    // No menu for an item without items, since an empty one never opens to unmark the item.
    collection.menuForItem = { [unowned self] index in
      let items = menuItems(collection.selectionIndexPaths.contains(index) ? selectedIds : [item(at: index).id])
      guard !items.isEmpty else { return nil }

      let menu = NSMenu()
      menu.items = items
      return menu
    }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none
  }

  /// Shows `shown`, keeping the selected items that are still there selected. The same items in the same places only show their
  /// names and icons again.
  func show(_ shown: [(title: String?, items: [GridItem])]) {
    let kept = Set(selectedIds)
    let isSame = shown.map { $0.items.map(\.id) } == sections.map { $0.items.map(\.id) } && shown.map(\.title) == sections.map(\.title)
    sections = shown

    guard !isSame else {
      for index in collection.indexPathsForVisibleItems() { configure(collection.item(at: index), at: index) }

      return
    }

    collection.reloadData()
    collection.selectionIndexPaths = indexPaths(of: kept)
  }

  /// Selects the items with `ids` and scrolls to the first, without reporting it.
  func select(_ ids: [AnyHashable]) {
    let indexes = indexPaths(of: Set(ids))
    collection.selectionIndexPaths = indexes

    if let first = indexes.min() { collection.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }
  }

  /// Edits the name of the item with `id` in place; false when it doesn't show.
  func beginRename(_ id: AnyHashable, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) -> Bool {
    guard let index = indexPaths(of: [id]).first else { return false }

    collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)

    guard let cell = collection.item(at: index) as? IconGridItem else { return false }

    return cell.beginRename(item(at: index).name, settings: Self.settings, commit: commit, cancel: cancel)
  }

  private func indexPaths(of ids: Set<AnyHashable>) -> Set<IndexPath> {
    var found = Set<IndexPath>()

    for (section, listed) in sections.enumerated() {
      for (row, item) in listed.items.enumerated() where ids.contains(item.id) { found.insert(IndexPath(item: row, section: section)) }
    }

    return found
  }

  private func item(at index: IndexPath) -> GridItem { sections[index.section].items[index.item] }

  private func configure(_ cell: NSCollectionViewItem?, at index: IndexPath) {
    let shown = item(at: index)
    (cell as? IconGridItem)?.show(name: shown.name, icon: shown.icon, toolTip: shown.toolTip ?? shown.name, settings: Self.settings)
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let cell = collectionView.makeItem(withIdentifier: IconGridItem.identifier, for: indexPath)
    configure(cell, at: indexPath)
    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { onSelect() }

  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { onSelect() }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: IconGridHeader.identifier, for: indexPath)
    (header as? IconGridHeader)?.title.stringValue = sections[indexPath.section].title ?? ""
    return header
  }

  /// Only a titled section has a header.
  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    guard sections[section].title != nil else { return .zero }

    return NSSize(width: collectionView.bounds.width, height: IconGridHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
  }

  func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
    indexPaths.contains { item(at: $0).file != nil }
  }

  func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
    item(at: indexPath).file.map { $0 as NSURL }
  }
}
