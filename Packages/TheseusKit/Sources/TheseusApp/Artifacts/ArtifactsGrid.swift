import AppKit
import FolderKit
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

/// The Artifacts sidebar's icon view: each artifact's icon over its name, in the list's sections, drawn as Finder's icon view draws
/// them. A double click or Return opens an item, and a right click offers its menu.
@MainActor
final class ArtifactsGrid: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private static let settings = FolderIconViewSettings(iconSize: 48, iconSpacing: 25, textSize: 11)
  private static let inset = 8.0
  let scroll = NSScrollView()
  let collection = ViewerCollectionView()
  var onOpen: (LocalArtifact) -> Void = { _ in }
  /// The selected artifact, nil once nothing is selected.
  var onSelect: (LocalArtifact?) -> Void = { _ in }
  var menuItems: (LocalArtifact) -> [NSMenuItem] = { _ in [] }
  private let flow = NSCollectionViewFlowLayout()
  private var sections: [(title: String?, artifacts: [LocalArtifact])] = []

  override init() {
    super.init()
    flow.scrollDirection = .vertical
    flow.minimumLineSpacing = 0
    flow.minimumInteritemSpacing = 0
    flow.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    collection.collectionViewLayout = flow
    collection.register(ViewerIconItem.self, forItemWithIdentifier: ViewerIconItem.identifier)
    collection.register(ViewerSectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ViewerSectionHeader.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .sidebarArtifacts))
    collection.onDoubleClick = { [unowned self] index in onOpen(artifact(at: index)) }
    collection.onOpen = { [unowned self] in
      guard let index = collection.selectionIndexPaths.first else { return }

      onOpen(artifact(at: index))
    }
    collection.menuForItem = { [unowned self] index in
      let menu = NSMenu()
      menu.items = menuItems(artifact(at: index))
      return menu
    }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none
  }

  /// Shows the sections that have artifacts, with the one in `selected` selected.
  func show(_ shown: [ArtifactsSidebar.Section], selected: URL?) {
    sections = shown.filter { !$0.rows.isEmpty }.map { ($0.header, $0.rows) }
    collection.reloadData()
    select(selected)
  }

  /// Selects the artifact in `folder` without reporting it, or nothing for nil.
  func select(_ folder: URL?) {
    for (section, listed) in sections.enumerated() {
      guard let item = listed.artifacts.firstIndex(where: { $0.folder == folder }) else { continue }

      let index = IndexPath(item: item, section: section)
      collection.selectionIndexPaths = [index]
      collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
      return
    }

    collection.selectionIndexPaths = []
  }

  private func artifact(at index: IndexPath) -> LocalArtifact { sections[index.section].artifacts[index.item] }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].artifacts.count }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)
    let artifact = artifact(at: indexPath)
    (item as? ViewerIconItem)?.show(name: artifact.manifest.name, icon: artifact.icon(points: Self.settings.iconSize), toolTip: artifact.folder.path, settings: Self.settings)
    return item
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { onSelect(indexPaths.first.map(artifact(at:))) }

  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
    if collection.selectionIndexPaths.isEmpty { onSelect(nil) }
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ViewerSectionHeader.identifier, for: indexPath)
    (header as? ViewerSectionHeader)?.title.stringValue = sections[indexPath.section].title ?? ""
    return header
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    guard sections[section].title != nil else { return NSSize(width: 0, height: Self.inset) }

    return NSSize(width: collectionView.bounds.width, height: ViewerSectionHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
  }
}

extension LocalArtifact {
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
