import AppKit
import FolderKit

/// The grid along the bottom of the Viewer: every item as an icon with one line under it, in the order they first appeared, the
/// selected one marked the way Finder's gallery marks it. Selecting an item shows it. Each group is a section, parted from the one
/// before by a line. Items wrap to the grid's width, and it scrolls when they need more height than it has.
final class ViewerStrip: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private static let widthKey = "ViewerStripWidth"
  private static let heightKey = "ViewerStripHeight"
  private static let offKey = "ViewerThumbnailsOff"
  static let settings = FolderIconViewSettings(iconSize: 64, iconSpacing: 25, textSize: 11)
  static let sideInset = 6.0
  private static let endInset = 4.0
  /// How many rows a grid the user never resized shows before it scrolls.
  private static let fittedRows = 3.0
  static var rowHeight: Double { settings.itemHeight }
  static var leastWidth: Double { 2 * sideInset + settings.itemWidth }
  static var leastHeight: Double { 2 * endInset + rowHeight }

  /// The size the user dragged the grid to, the same for every Viewer and kept across launches; 0 when never resized.
  static var savedWidth: Double {
    get { UserDefaults.standard.double(forKey: widthKey) }
    set { UserDefaults.standard.set(newValue, forKey: widthKey) }
  }

  static var savedHeight: Double {
    get { UserDefaults.standard.double(forKey: heightKey) }
    set { UserDefaults.standard.set(newValue, forKey: heightKey) }
  }

  /// The user hid the grid, in every Viewer and across launches.
  static var isOff: Bool {
    get { UserDefaults.standard.bool(forKey: offKey) }
    set { UserDefaults.standard.set(newValue, forKey: offKey) }
  }

  var onPresent: (String) -> Void = { _ in }
  /// A click or Return on an item, which presents it unless set.
  var onChoose: ((String) -> Void)?
  /// Space on an item, which presents it like Return unless set.
  var onSpace: ((String) -> Void)? {
    didSet { collection.onSpace = onSpace.map { space in { [unowned self] in chosenId.map(space) } } }
  }
  var onRemove: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private var items: [ViewerItem] = []
  /// The items split where one group ends and the next starts.
  private var sections: [[ViewerItem]] = []
  private var selectedId: String?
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
    collection.register(ViewerSeparatorView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ViewerSeparatorView.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .viewerItems))
    collection.onClick = { [unowned self] index in (onChoose ?? onPresent)(item(at: index).id) }
    collection.onOpen = { [unowned self] in chosenId.map(onChoose ?? onPresent) }
    collection.menuForItem = { [unowned self] index in menuForItem(item(at: index).id) }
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

    self.items = items
    sections = items.indices.reduce(into: []) { sections, index in
      if index == 0 || items[index - 1].group != items[index].group { sections.append([]) }

      sections[sections.count - 1].append(items[index])
    }
    selectedId = selected
    version = thumbnails.version
    collection.reloadData()
    collection.selectionIndexPaths = Set(sections.indices.flatMap { section in sections[section].indices.filter { sections[section][$0].id == selected }.map { IndexPath(item: $0, section: section) } })

    if moved, let index = collection.selectionIndexPaths.first {
      collection.layoutSubtreeIfNeeded()
      collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    }
  }

  /// The width that fits the largest group on one row.
  var fittedWidth: Double { 2 * Self.sideInset + Self.settings.itemWidth * Double(sections.map(\.count).max() ?? 1) + 1 }

  /// The height of every row at `width`, or of three rows when that is less.
  func fittedHeight(forWidth width: Double) -> Double { min(contentHeight(forWidth: width), 2 * Self.endInset + Self.rowHeight * Self.fittedRows) }

  /// The height that shows every item when the grid is `width` wide.
  func contentHeight(forWidth width: Double) -> Double {
    let columns = max(1, Int((width - 2 * Self.sideInset + 1) / Self.settings.itemWidth))
    let rows = sections.reduce(0) { rows, section in rows + (section.count + columns - 1) / columns }

    return 2 * Self.endInset + Self.rowHeight * Double(rows) + ViewerSeparatorView.height * Double(max(0, sections.count - 1))
  }

  private func item(at index: IndexPath) -> ViewerItem { sections[index.section][index.item] }

  /// The item the grid has selected now, which the arrow keys may have moved past the one `show` was given.
  private var chosenId: String? { collection.selectionIndexPaths.first.map { item(at: $0).id } }

  /// Selects the first item when nothing is selected, without presenting it.
  func selectFirstIfNone() {
    guard collection.selectionIndexPaths.isEmpty, !sections.isEmpty else { return }

    collection.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
  }

  private func indexPath(of id: String) -> IndexPath? {
    sections.indices.lazy.compactMap { section in self.sections[section].firstIndex { $0.id == id }.map { IndexPath(item: $0, section: section) } }.first
  }

  /// The item's icon cell, scrolled into view, while the grid shows.
  func cell(for id: String) -> ViewerIconItem? {
    guard !isHiddenOrHasHiddenAncestor, let index = indexPath(of: id) else { return nil }

    collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    collection.layoutSubtreeIfNeeded()
    return collection.item(at: index) as? ViewerIconItem
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = item(at: indexPath)
    let cell = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)

    if let thumbnails, let cell = cell as? ViewerIconItem {
      cell.show(item, icon: thumbnails.icon(for: item, width: Self.settings.iconSize), settings: Self.settings)
      cell.onRemove = item.isPinned ? nil : { [unowned self] in onRemove(item.id) }
    }

    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ViewerSeparatorView.identifier, for: indexPath)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    NSSize(width: collectionView.bounds.width, height: section == 0 ? 0 : ViewerSeparatorView.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: section == 0 ? Self.endInset : 0, left: Self.sideInset, bottom: section == sections.count - 1 ? Self.endInset : 0, right: Self.sideInset)
  }

  /// The arrow keys move the selection, and what is selected shows.
  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    if let index = indexPaths.first { onPresent(item(at: index).id) }
  }
}
