import AppKit
import FolderKit
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

/// The Library sidebar's icon view: each library item's icon over its name, in the list's sections, drawn as Finder's icon view draws
/// them. A double click or Return opens an item, and a right click offers its menu.
@MainActor
final class LibraryGrid: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private static let settings = FolderIconViewSettings(iconSize: 48, iconSpacing: 25, textSize: 11)
  private static let inset = 8.0
  let scroll = NSScrollView()
  let collection = IconCollectionView()
  var onOpen: (Library.Item) -> Void = { _ in }
  /// The selected library item, nil once nothing is selected.
  var onSelect: (Library.Item?) -> Void = { _ in }
  var menuItems: (Library.Item) -> [NSMenuItem] = { _ in [] }
  /// Whether the section titled so is open; a closed one shows its header alone.
  var isOpen: (String) -> Bool = { _ in true }
  var onToggle: (String, Bool) -> Void = { _, _ in }
  private let flow = NSCollectionViewFlowLayout()
  private var sections: [(title: String?, libraryItems: [Library.Item])] = []

  override init() {
    super.init()
    flow.scrollDirection = .vertical
    flow.minimumLineSpacing = 0
    flow.minimumInteritemSpacing = 0
    flow.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    collection.collectionViewLayout = flow
    collection.register(IconGridItem.self, forItemWithIdentifier: IconGridItem.identifier)
    collection.register(LibraryGridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: LibraryGridHeader.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .sidebarLibrary))
    collection.onDoubleClick = { [unowned self] index in onOpen(libraryItem(at: index)) }
    collection.onOpen = { [unowned self] in
      guard let index = collection.selectionIndexPaths.first else { return }

      onOpen(libraryItem(at: index))
    }
    collection.menuForItem = { [unowned self] index in
      let menu = NSMenu()
      menu.items = menuItems(libraryItem(at: index))
      return menu
    }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none
  }

  /// Shows the sections that have library items, with the one in `selected` selected.
  func show(_ shown: [LibrarySidebar.Section], selected: URL?) {
    sections = shown.filter { !$0.rows.isEmpty }.map { ($0.header, $0.rows) }
    reload(selected: selected)
  }

  /// Shows each section open or closed as `isOpen` says now, with the one in `selected` selected.
  func reload(selected: URL?) {
    collection.reloadData()
    select(selected)
  }

  /// Selects the library item in `folder` without reporting it, or nothing for nil.
  func select(_ folder: URL?) {
    for (section, listed) in sections.enumerated() where listed.title.map(isOpen) != false {
      guard let item = listed.libraryItems.firstIndex(where: { $0.folder == folder }) else { continue }

      let index = IndexPath(item: item, section: section)
      collection.selectionIndexPaths = [index]
      collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
      return
    }

    collection.selectionIndexPaths = []
  }

  private func libraryItem(at index: IndexPath) -> Library.Item { sections[index.section].libraryItems[index.item] }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
    guard let title = sections[section].title, !isOpen(title) else { return sections[section].libraryItems.count }

    return 0
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: IconGridItem.identifier, for: indexPath)
    let libraryItem = libraryItem(at: indexPath)
    (item as? IconGridItem)?.show(name: libraryItem.manifest.name, icon: libraryItem.icon(points: Self.settings.iconSize), toolTip: displayPath(libraryItem.folder.path, abbreviated: false), settings: Self.settings)
    return item
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { onSelect(indexPaths.first.map(libraryItem(at:))) }

  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
    if collection.selectionIndexPaths.isEmpty { onSelect(nil) }
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: LibraryGridHeader.identifier, for: indexPath)
    guard let header = (view as? LibraryGridHeader)?.header, let title = sections[indexPath.section].title else { return view }

    header.show(title: title)
    header.isOpen = isOpen(title)
    header.onToggle = { [unowned self] open in
      let selected = collection.selectionIndexPaths.first.map { libraryItem(at: $0).folder }
      onToggle(title, open)
      collection.reloadSections([indexPath.section])
      // A closed section's item leaves the selection.
      select(selected)
    }
    return view
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    guard sections[section].title != nil else { return NSSize(width: 0, height: Self.inset) }

    return NSSize(width: collectionView.bounds.width, height: CollapsibleHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
  }
}

/// A Library grid section's header, which closes and opens the section as the list's headers do.
final class LibraryGridHeader: NSView, NSCollectionViewElement {
  static let identifier = NSUserInterfaceItemIdentifier("LibraryGridHeader")
  let header = CollapsibleHeader(leading: 16)

  override init(frame: NSRect) {
    super.init(frame: frame)
    header.translatesAutoresizingMaskIntoConstraints = false
    addSubview(header)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: topAnchor),
      header.leadingAnchor.constraint(equalTo: leadingAnchor),
      header.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("LibraryGridHeader is built in code") }

  /// Clicks off the chevron land on the empty space around the items.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit is NSButton ? hit : nil
  }
}

extension Library.Item {
  /// An applet's icon, or a web page's document icon, `points` square.
  @MainActor func icon(points: Double) -> NSImage {
    guard !isApplet else { return AppletIcon.image(for: manifest, points: points) }

    let page = NSWorkspace.shared.icon(for: .html)
    return NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
      page.draw(in: rect)
      return true
    }
  }
}
