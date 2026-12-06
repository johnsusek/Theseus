import AppKit
import FolderKit
import Quartz

/// The start page: what the transcript showed, the images its tools returned and its prompts attached, and what the user opened, as
/// icons with one line under them in a section each. A click or Return opens a page or file in a tab and shows an image in Quick Look,
/// whose arrow keys step through every image on the page.
final class ViewerHome: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private enum Entry {
    case item(ViewerItem)
    case image(ViewerImage)
  }

  static let settings = FolderIconViewSettings(iconSize: 64, iconSpacing: 25, textSize: 11)
  private static let inset = 12.0

  var onChoose: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private let placeholder = ViewerPlaceholder()
  private var items: [ViewerItem] = []
  private var images: [ViewerImage] = []
  private var sections: [(title: String, entries: [Entry])] = []
  private var pictures: [String: NSImage] = [:]
  /// What Quick Look steps through: the images on the page in order.
  fileprivate var previews: [(id: String, url: URL)] = []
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
    collection.onClick = { [unowned self] index in open(entry(at: index)) }
    collection.onOpen = { [unowned self] in collection.selectionIndexPaths.first.map { open(entry(at: $0)) } }
    collection.menuForItem = { [unowned self] index in
      guard case .item(let item) = entry(at: index) else { return nil }

      return menuForItem(item.id)
    }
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

  func show(_ items: [ViewerItem], images: [ViewerImage], thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items || images != self.images || thumbnails.version != version else { return }

    self.items = items
    self.images = images
    version = thumbnails.version
    pictures = pictures.filter { picture in images.contains { $0.id == picture.key } }
    sections = [
      (String(localized: .viewerHomeFromClaude), items.filter(\.isFromClaude).map(Entry.item)),
      (String(localized: .viewerHomeToolResults), images.filter { !$0.isAttached }.map(Entry.image)),
      (String(localized: .viewerHomeAttached), images.filter(\.isAttached).map(Entry.image)),
      (String(localized: .viewerHomeOpened), items.filter { !$0.isFromClaude }.map(Entry.item))
    ].filter { !$0.entries.isEmpty }
    collection.reloadData()
    placeholder.isHidden = !sections.isEmpty
  }

  private func entry(at index: IndexPath) -> Entry { sections[index.section].entries[index.item] }

  private func open(_ entry: Entry) {
    switch entry {
    case .item(let item): onChoose(item.id)
    case .image(let image): quickLook(image)
    }
  }

  private func picture(of image: ViewerImage) -> NSImage {
    if let picture = pictures[image.id] { return picture }

    let picture = NSImage(data: image.thumbnail.data) ?? NSImage(size: NSSize(width: 1, height: 1))
    pictures[image.id] = picture
    return picture
  }

  /// The item's icon cell, scrolled into view, while the start page shows.
  func cell(for id: String) -> ViewerIconItem? {
    let index = sections.indices.lazy.compactMap { section in
      self.sections[section].entries.firstIndex { entry in if case .item(let item) = entry { item.id == id } else { false } }.map { IndexPath(item: $0, section: section) }
    }.first
    guard !isHiddenOrHasHiddenAncestor, let index else { return nil }

    collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    collection.layoutSubtreeIfNeeded()
    return collection.item(at: index) as? ViewerIconItem
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].entries.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)
    guard let cell = item as? ViewerIconItem else { return item }

    switch entry(at: indexPath) {
    case .item(let item):
      if let thumbnails { cell.show(name: item.label, icon: thumbnails.icon(for: item, width: Self.settings.iconSize), symbol: item.origin.symbol, toolTip: item.address, settings: Self.settings) }
    case .image(let image):
      cell.show(name: image.name, icon: picture(of: image), toolTip: image.name, settings: Self.settings)
    }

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

  // MARK: Quick Look

  private func quickLook(_ image: ViewerImage) {
    previews = sections.flatMap(\.entries).compactMap { entry in
      guard case .image(let image) = entry, let url = image.thumbnail.previewURL else { return nil }

      return (image.id, url)
    }
    guard let start = previews.firstIndex(where: { $0.id == image.id }), let panel = QLPreviewPanel.shared() else { return NSSound.beep() }

    window?.makeFirstResponder(collection)

    if panel.isVisible, panel.dataSource === self {
      panel.reloadData()
    } else {
      panel.makeKeyAndOrderFront(nil)
    }

    panel.currentPreviewItemIndex = start
  }

  /// Where an image's icon draws on screen, which Quick Look zooms from and back to.
  private func iconFrame(_ id: String) -> NSRect? {
    let index = sections.indices.lazy.compactMap { section in
      self.sections[section].entries.firstIndex { entry in if case .image(let image) = entry { image.id == id } else { false } }.map { IndexPath(item: $0, section: section) }
    }.first
    guard let index, let window, let cell = collection.item(at: index) as? ViewerIconItem else { return nil }

    return window.convertToScreen(cell.view.convert(cell.view.bounds, to: nil))
  }
}

extension ViewerHome: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
  // Quick Look calls these on the main thread, though AppKit leaves them nonisolated.
  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { !previews.isEmpty } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = self
      panel.delegate = self
    }
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
      previews = []
    }
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previews.count }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previews[index].url as NSURL }

  func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
    previews.first { $0.url == item.previewItemURL }.flatMap { iconFrame($0.id) } ?? .zero
  }
}
